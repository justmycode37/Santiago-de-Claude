//! Journey planning and walk leg geometry.

use crate::moment::{Instant, Moment};
use crate::state::{level_f, App, Endpoint, Reach, ACCESS_BUFFER_S};
use crate::{pb, said, wire};
use kante_core::{
    time::{self, Date, Secs},
    *,
};
use kante_link::ends::{self, End};
use kante_raptor::{Journey, Leg, Onboard, Query};
use rayon::prelude::*;
use rustc_hash::FxHashMap;
use std::sync::{atomic::AtomicBool, Arc, OnceLock};

pub mod restore;
use restore::Wanted;

const LONG_WALK_SAVES: Secs = 30 * 60;
const FARTHEST_REACH: Secs = 90 * 60;
const LONGEST_WALK_M: f32 = 20_000.0;
const NO_STOP: &str = "no public transport stop within walking distance of the destination";
pub const MAX_VIA_STAY_S: u32 = 12 * 3600;

pub fn profile_from(o: &wire::PlanOptions) -> WalkProfile {
    WalkProfile {
        speed_mps: if o.walk_speed.is_finite() { o.walk_speed.clamp(0.4, 3.0) } else { DEFAULT_SPEED_MPS },
        stairs: o.stairs,
        escalators: o.escalators && !o.wheelchair,
        lifts: true,
        wheelchair: o.wheelchair,
        backwards: false,
    }
}

pub fn line_title(l: &pb::Line) -> String {
    if l.name.is_empty() {
        return match l.mode() {
            pb::Mode::Cableway => "Cableway".into(),
            pb::Mode::Funicular => "Funicular".into(),
            pb::Mode::Boat => "Boat".into(),
            pb::Mode::Lift => "Lift".into(),
            _ => l.category.clone(),
        };
    }
    let word = match l.mode() {
        pb::Mode::Bus | pb::Mode::OnDemand => "Bus",
        pb::Mode::Tram => "Tram",
        pb::Mode::Boat => "Boat",
        pb::Mode::Metro => "Metro",
        _ => "",
    };
    if word.is_empty() || (l.name.chars().next().is_some_and(char::is_alphabetic) && l.mode() != pb::Mode::Boat) {
        l.name.clone()
    } else {
        format!("{word} {}", l.name)
    }
}

pub fn noun_word(noun: pb::QuayNoun) -> &'static str {
    match noun {
        pb::QuayNoun::Track => "platform",
        pb::QuayNoun::Bay => "bay",
        pb::QuayNoun::Pier => "pier",
        _ => "stop",
    }
}

fn set_walk_time(w: &mut pb::Walk, dep: Option<i64>, dur: i64) {
    let dep = dep.unwrap_or_else(|| i64::from(w.dep));
    (w.dep, w.arr, w.duration_s) = (wire::ts(dep), wire::ts(dep + dur), wire::secs(dur.max(0)));
    if w.approximate {
        if let Some(st) = w.steps.first_mut() {
            st.dur_s = w.duration_s.max(0) as u32;
        }
    }
}

fn is_far(far: &[(StopIdx, Secs)], s: StopIdx) -> bool {
    far.iter().any(|&(f, _)| f == s)
}

pub struct WalkEnd {
    pub name: String,
    pub pos: LatLon,
    pub stop: Option<StopIdx>,
    pub end: End,
}
struct ViaEnd {
    to: WalkEnd,
    from: WalkEnd,
    station: Option<StationIdx>,
    stay: i64,
}

#[derive(Clone, Copy, PartialEq, Eq, Hash)]
struct WalkMemoKey {
    kind: u8,
    from: StopIdx,
    to: StopIdx,
    limit: Option<u32>,
}

#[derive(Default)]
struct PlanMemo {
    stops: parking_lot::Mutex<FxHashMap<StopIdx, Arc<OnceLock<WalkEnd>>>>,
    walks: parking_lot::Mutex<FxHashMap<WalkMemoKey, Arc<OnceLock<wire::WalkOut>>>>,
}

impl PlanMemo {
    fn stop_end(&self, app: &App, s: StopIdx) -> Arc<OnceLock<WalkEnd>> {
        let cell = self.stops.lock().entry(s).or_insert_with(|| Arc::new(OnceLock::new())).clone();
        cell.get_or_init(|| app.stop_end(s));
        cell
    }
    #[allow(clippy::too_many_arguments)]
    fn walk_leg_within(
        &self,
        app: &App,
        kind: pb::WalkKind,
        a: &WalkEnd,
        b: &WalkEnd,
        dep: i64,
        arr: i64,
        profile: &WalkProfile,
        limit: Option<f32>,
    ) -> wire::WalkOut {
        let kind_id = match kind {
            pb::WalkKind::Access => 0,
            pb::WalkKind::Egress => 1,
            pb::WalkKind::Transfer => 2,
            _ => return app.walk_leg_within(kind, a, b, dep, arr, profile, limit),
        };
        let key = WalkMemoKey {
            kind: kind_id,
            from: a.stop.unwrap_or(NONE),
            to: b.stop.unwrap_or(NONE),
            limit: limit.map(f32::to_bits),
        };
        let cell = self.walks.lock().entry(key).or_insert_with(|| Arc::new(OnceLock::new())).clone();
        let mut out = cell.get_or_init(|| app.walk_leg_within(kind, a, b, dep, arr, profile, limit)).clone();
        set_walk_time(&mut out.walk, Some(dep), (arr - dep).max(0));
        out
    }
    #[allow(clippy::too_many_arguments)]
    fn walk_ends(
        memo: Option<&Self>,
        app: &App,
        kind: pb::WalkKind,
        a: Result<&WalkEnd, StopIdx>,
        b: Result<&WalkEnd, StopIdx>,
        dep: i64,
        arr: i64,
        profile: &WalkProfile,
        limit: Option<f32>,
    ) -> wire::WalkOut {
        if let Some(m) = memo {
            let (ca, cb) = (a.err().map(|s| m.stop_end(app, s)), b.err().map(|s| m.stop_end(app, s)));
            let (wa, wb) = (
                a.unwrap_or_else(|_| ca.as_ref().unwrap().get().unwrap()),
                b.unwrap_or_else(|_| cb.as_ref().unwrap().get().unwrap()),
            );
            return m.walk_leg_within(app, kind, wa, wb, dep, arr, profile, limit);
        }
        let (ea, eb) = (a.err().map(|s| app.stop_end(s)), b.err().map(|s| app.stop_end(s)));
        app.walk_leg_within(
            kind,
            a.unwrap_or_else(|_| ea.as_ref().unwrap()),
            b.unwrap_or_else(|_| eb.as_ref().unwrap()),
            dep,
            arr,
            profile,
            limit,
        )
    }
}

enum BuiltLeg {
    Ride(pb::RideLeg),
    Walk(wire::WalkOut),
}

fn alert(severity: pb::AlertSeverity, kind: pb::AlertKind, leg: Option<usize>, text: String) -> pb::JourneyAlert {
    pb::JourneyAlert { severity: severity as i32, kind: kind as i32, leg: leg.map(|l| l as u32), text }
}

impl App {
    fn stop_end(&self, s: StopIdx) -> WalkEnd {
        let stop = &self.tt.stops[s as usize];
        let railish = Mode::Rail.bit() | Mode::Metro.bit() | Mode::RackRail.bit() | Mode::Funicular.bit();
        let snap = self.snap(s);
        let end = match self.walk.as_ref() {
            Some(w) => End::stop(w, stop.pos, snap, stop.modes & railish != 0),
            None => End::exact(stop.pos, snap),
        };
        WalkEnd { name: self.stop_name(s).to_string(), pos: stop.pos, stop: Some(s), end }
    }

    fn walk_point(&self, e: &WalkEnd) -> pb::WalkPoint {
        pb::WalkPoint { name: e.name.clone(), pos: Some(wire::ll_of(e.pos)), quay: e.stop.map(|s| self.quay(s)) }
    }

    pub fn walk_leg(
        &self,
        kind: pb::WalkKind,
        a: &WalkEnd,
        b: &WalkEnd,
        dep: i64,
        arr: i64,
        profile: &WalkProfile,
    ) -> wire::WalkOut {
        let limit =
            matches!(kind, pb::WalkKind::Access | pb::WalkKind::Egress | pb::WalkKind::ToVia | pb::WalkKind::FromVia)
                .then_some((arr - dep).max(0) as f32);
        self.walk_leg_within(kind, a, b, dep, arr, profile, limit)
    }

    #[allow(clippy::too_many_arguments)]
    fn walk_leg_within(
        &self,
        kind: pb::WalkKind,
        a: &WalkEnd,
        b: &WalkEnd,
        dep: i64,
        arr: i64,
        profile: &WalkProfile,
        limit: Option<f32>,
    ) -> wire::WalkOut {
        let speed = profile.speed_mps;
        let mut leg = pb::Walk {
            kind: kind as i32,
            from: Some(self.walk_point(a)),
            to: Some(self.walk_point(b)),
            dep: wire::ts(dep),
            arr: wire::ts(arr),
            duration_s: wire::secs((arr - dep).max(0)),
            step_free: true,
            ..Default::default()
        };
        let (mut unsure_end, mut drawn_s) = (false, None);
        if a.stop.is_some() && a.stop == b.stop {
            (leg.geometry, leg.levels) = (wire::path_ll(&[a.pos, a.pos]), vec![pb::Floor { level: None }; 2]);
            return wire::WalkOut { walk: leg, unsure_end, drawn_s };
        }
        match self.walk.as_ref().and_then(|w| ends::walk_within(w, &a.end, &b.end, profile, limit)) {
            Some(w) => {
                let d = ends::draw(&a.end, &b.end, &w);
                let p = &w.path;
                leg.geometry = wire::path_ll(&d.geometry);
                leg.levels = d.levels.iter().map(|l| pb::Floor { level: level_f(*l) }).collect();
                (leg.approx_start, leg.approx_end, leg.network) =
                    (d.approx_start, d.approx_end, Some(pb::Range { from: d.head, to: d.path_end }));
                (unsure_end, drawn_s) = (w.from.unsure || w.to.unsure, Some(w.secs.ceil() as i64));
                leg.distance_m = w.dist_m.round() as u32;
                (
                    leg.stairs_up,
                    leg.stairs_down,
                    leg.lifts,
                    leg.escalators,
                    leg.unmapped_level_changes,
                    leg.step_free,
                ) = (
                    p.stairs_up.into(),
                    p.stairs_down.into(),
                    p.lifts.into(),
                    p.escalators.into(),
                    p.unmapped_level_changes.into(),
                    d.step_free,
                );
                if kind == pb::WalkKind::Direct {
                    set_walk_time(&mut leg, Some(dep), w.secs.ceil() as i64);
                }
            }
            None => {
                let d = a.pos.dist_m(&b.pos);
                (leg.approximate, leg.step_free, leg.distance_m) = (true, false, (d * 1.35).round() as u32);
                (leg.geometry, leg.levels) = (wire::path_ll(&[a.pos, b.pos]), vec![pb::Floor { level: None }; 2]);
                if kind == pb::WalkKind::Direct {
                    set_walk_time(&mut leg, Some(dep), (d * 1.35 / speed).ceil() as i64);
                }
                leg.steps = vec![pb::WalkStep {
                    kind: pb::WalkStepKind::Walk as i32,
                    text: format!("Walk about {} m to {}", leg.distance_m, b.name),
                    dist_m: leg.distance_m,
                    dur_s: leg.duration_s.max(0) as u32,
                    from: 0,
                    to: 1,
                    ..Default::default()
                }];
            }
        }
        if leg.approx_start.is_some() || leg.approx_end.is_some() || leg.approximate {
            (leg.step_free, unsure_end) = (false, true);
        }
        wire::WalkOut { walk: leg, unsure_end, drawn_s }
    }

    pub fn stop_call(&self, trip: TripIdx, date: Date, pos: usize, live: Option<&TripLive>) -> pb::StopCall {
        let tt = &self.tt;
        let pat = tt.trips[trip as usize].pattern;
        let (stops, flags) = (tt.pattern_stops(pat), tt.pattern_flags(pat)[pos]);
        let (planned, n) = (stops[pos], stops.len());
        let actual = live.map(|l| l.quay_at(pos)).filter(|&q| q != NONE && q != planned);
        wire::stop_call(
            pos as u16,
            self.quay(actual.unwrap_or(planned)),
            (pos > 0).then(|| time::to_unix(date, tt.arr(trip, pos))),
            (pos + 1 < n).then(|| time::to_unix(date, tt.dep(trip, pos))),
            live.filter(|l| pos > 0 && l.is_live_at(pos)).map(|l| l.arr_delay_at(pos)),
            live.filter(|l| pos + 1 < n && l.is_live_at(pos)).map(|l| l.dep_delay_at(pos)),
            actual.map(|_| tt.stops[planned as usize].label.clone()),
            live.is_some_and(|l| l.is_skipped(pos)),
            flags & (FLAG_PICKUP_ON_REQUEST | FLAG_DROPOFF_ON_REQUEST) != 0,
            live.is_some_and(|l| l.is_live_at(pos)),
            self.occupancy_at(trip, date, pos),
        )
    }

    pub fn live_state_pb(live: Option<&TripLive>) -> pb::LiveState {
        match live {
            Some(l) if l.observed_pos >= 0 => pb::LiveState::Observed,
            Some(_) => pb::LiveState::Predicted,
            None => pb::LiveState::Timetable,
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn ride_leg(
        &self,
        trip: TripIdx,
        date: Date,
        from_pos: usize,
        to_pos: usize,
        stay: bool,
        onboard: bool,
        live: Option<&dyn LiveView>,
    ) -> pb::RideLeg {
        let tt = &self.tt;
        let (t, tl) = (&tt.trips[trip as usize], live.and_then(|l| l.trip(date, trip)));
        let stops = tt.pattern_stops(t.pattern);
        let calls: Vec<pb::StopCall> = (from_pos..=to_pos).map(|p| self.stop_call(trip, date, p, tl)).collect();
        let geometry = wire::polyline(calls.iter().filter_map(|c| c.quay.as_ref()?.pos).map(|p| (p.lat_e7, p.lon_e7)));
        let (path, path_at, straight_hops) = self
            .shapes
            .as_ref()
            .and_then(|_| {
                crate::liveapi::run_path(self, &crate::liveapi::Run::of_trip(self, trip, date, tl), from_pos, to_pos)
            })
            .unwrap_or_default();
        let (towards, bearing) = stops.get(from_pos + 1).map_or((None, None), |&nb| {
            let (a, b) = (&tt.stops[stops[from_pos] as usize], &tt.stops[nb as usize]);
            (Some(self.stop_name(nb).to_string()), Some(a.pos.bearing_deg(&b.pos).round()))
        });
        let number = tt.str(t.short_name);
        let mut it = calls.into_iter();
        let first = it.next().expect("ride has a first call");
        let mut rest: Vec<pb::StopCall> = it.collect();
        let last = rest.pop().unwrap_or_else(|| first.clone());
        pb::RideLeg {
            line: Some(self.line_badge(trip)),
            headsign: tt.str(t.headsign).to_string(),
            number: (!number.is_empty()).then(|| number.to_string()),
            trip_id: tt.trip_gtfs_id(trip).to_string(),
            service_date: time::fmt_date(date),
            from: Some(first),
            to: Some(last),
            intermediate: rest,
            geometry,
            path,
            path_at,
            straight_hops,
            stay_on_board: stay,
            onboard,
            headway_s: (t.flags & TRIP_FREQUENCY != 0).then_some(u32::from(t.headway_s)),
            cancelled: tl.is_some_and(|l| l.cancelled),
            live: Self::live_state_pb(tl) as i32,
            towards,
            bearing,
            other_ways: Vec::new(),
            change_stops: Vec::new(),
            bikes: i32::from((t.flags & TRIP_BIKES) >> TRIP_BIKES_SHIFT),
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn journey(
        &self,
        j: &Journey,
        date: Date,
        from: &WalkEnd,
        to: &WalkEnd,
        from_st: Option<StationIdx>,
        to_st: Option<StationIdx>,
        profile: &WalkProfile,
        margin: Secs,
        longest_walk: Secs,
        live: Option<&dyn LiveView>,
        memo: Option<&PlanMemo>,
        vias: &[ViaEnd],
    ) -> pb::Journey {
        let ux = |s: Secs| time::to_unix(date, s);
        let walk_leg =
            |kind: pb::WalkKind, a: Result<&WalkEnd, StopIdx>, b: Result<&WalkEnd, StopIdx>, dep: i64, arr: i64| {
                let limit = matches!(
                    kind,
                    pb::WalkKind::Access | pb::WalkKind::Egress | pb::WalkKind::ToVia | pb::WalkKind::FromVia
                )
                .then_some((arr - dep).max(0) as f32);
                PlanMemo::walk_ends(memo, self, kind, a, b, dep, arr, profile, limit)
            };
        let long_walk_alert = |leg: usize, whither: &str| {
            alert(
                pb::AlertSeverity::Info,
                pb::AlertKind::LongWalk,
                Some(leg),
                format!("The walk {whither} is longer than your maximum walk of {} min", longest_walk / 60),
            )
        };
        let (mut legs, mut changes, mut alerts) =
            (Vec::with_capacity(j.legs.len()), Vec::<(usize, StopIdx, StopIdx, i64)>::new(), Vec::new());
        let (mut place_at, mut via_stays): (Option<i64>, Vec<(usize, i64)>) = (None, Vec::new());
        let mut stays: Vec<(usize, i64)> = Vec::new();
        let mut key: u64 = 1469598103934665603;
        let mut mix = |v: u64| key = (key ^ v).wrapping_mul(1099511628211);

        for (li, leg) in j.legs.iter().enumerate() {
            match *leg {
                Leg::Access { to: s, dep, arr } | Leg::Egress { from: s, dep, arr } => {
                    let is_acc = matches!(leg, Leg::Access { .. });
                    if (if is_acc { from_st } else { to_st }) == Some(self.stop_station(s)) && arr - dep <= 0 {
                        continue;
                    }
                    let buf = (ACCESS_BUFFER_S as i64).min((arr - dep) as i64);
                    if arr - dep > longest_walk {
                        alerts.push(long_walk_alert(
                            legs.len(),
                            &format!("{} {}", if is_acc { "to" } else { "from" }, self.stop_name(s)),
                        ));
                    }
                    let (kind, a, b) = if is_acc {
                        (pb::WalkKind::Access, Ok(from), Err(s))
                    } else {
                        (pb::WalkKind::Egress, Err(s), Ok(to))
                    };
                    let mut w = walk_leg(kind, a, b, ux(dep), ux(arr) - buf);
                    if let Some(s) = w.drawn_s {
                        let wdep = is_acc.then(|| (i64::from(w.walk.dep) + s).min(ux(arr)) - s);
                        set_walk_time(&mut w.walk, wdep, s);
                    }
                    if is_acc {
                        if let Some(&Leg::Ride { dep: next, .. }) = j.legs.get(li + 1).filter(|_| !vias.is_empty()) {
                            via_stays.push((legs.len(), (next - arr).max(0) as i64));
                        }
                    }
                    legs.push(BuiltLeg::Walk(w));
                }
                Leg::ToVia { via, from: s, dep, arr } => {
                    let v = &vias[via as usize];
                    // (a stay where the ride before stops: the planner sets out after it)
                    if let Some(&Leg::Ride { arr: got, .. }) = li.checked_sub(1).and_then(|p| j.legs.get(p)) {
                        stays.push((legs.len(), (dep - got).max(0) as i64));
                    }
                    if s != NONE && v.station == Some(self.stop_station(s)) && arr - dep <= 0 {
                        place_at = Some(ux(arr));
                        continue;
                    }
                    let mut w = match s {
                        NONE => walk_leg(pb::WalkKind::ToVia, Ok(from), Ok(&v.to), ux(dep), ux(arr)),
                        _ => walk_leg(
                            pb::WalkKind::ToVia,
                            Err(s),
                            Ok(&v.to),
                            ux(dep),
                            ux(arr) - (ACCESS_BUFFER_S as i64).min((arr - dep) as i64),
                        ),
                    };
                    if let Some(d) = w.drawn_s {
                        let wdep = (s == NONE).then(|| i64::from(w.walk.arr) - d);
                        set_walk_time(&mut w.walk, wdep, d);
                    }
                    let long = if s == NONE { i64::from(w.walk.duration_s) } else { (arr - dep) as i64 };
                    if long > longest_walk as i64 {
                        alerts.push(long_walk_alert(legs.len(), &format!("to {}", v.to.name)));
                    }
                    place_at = Some(i64::from(w.walk.arr));
                    legs.push(BuiltLeg::Walk(w));
                }
                Leg::FromVia { via, to: s, dep, arr } => {
                    let v = &vias[via as usize];
                    let next = match j.legs.get(li + 1) {
                        Some(&Leg::Ride { dep, .. }) => dep,
                        _ => arr,
                    };
                    let m = if legs.iter().any(|l| matches!(l, BuiltLeg::Ride(_))) { margin } else { 0 };
                    let later = if s == NONE { 0 } else { (next - arr - m).max(0) as i64 };
                    stays.push((legs.len(), v.stay + later));
                    if s != NONE && v.station == Some(self.stop_station(s)) && arr - dep <= 0 {
                        if matches!(legs.last(), Some(BuiltLeg::Walk(w)) if w.walk.kind() == pb::WalkKind::ToVia) {
                            via_stays.push((legs.len() - 1, v.stay + (next - arr) as i64));
                        }
                        if !place_at.is_some_and(|t| t + v.stay + later > ux(next)) {
                            place_at = None;
                            continue;
                        }
                    }
                    let mut w = match s {
                        NONE => walk_leg(pb::WalkKind::FromVia, Ok(&v.from), Ok(to), ux(dep), ux(arr)),
                        _ => walk_leg(
                            pb::WalkKind::FromVia,
                            Ok(&v.from),
                            Err(s),
                            ux(dep),
                            ux(arr) - (ACCESS_BUFFER_S as i64).min((arr - dep) as i64),
                        ),
                    };
                    if let Some(d) = w.drawn_s {
                        let wdep = (s != NONE).then(|| (i64::from(w.walk.dep) + d).min(ux(arr)) - d);
                        set_walk_time(&mut w.walk, wdep, d);
                    }
                    if let Some(t) = place_at.take().map(|t| t + v.stay).filter(|&t| i64::from(w.walk.dep) < t) {
                        let dur = i64::from(w.walk.duration_s);
                        set_walk_time(&mut w.walk, Some(t), dur);
                    }
                    if s != NONE {
                        if i64::from(w.walk.arr) + later > ux(next) {
                            let (wdep, dur) = (i64::from(w.walk.dep) + later, i64::from(w.walk.duration_s));
                            set_walk_time(&mut w.walk, Some(wdep), dur);
                        }
                        via_stays.push((legs.len(), later));
                    }
                    let long = if s == NONE { i64::from(w.walk.duration_s) } else { (arr - dep) as i64 };
                    if long > longest_walk as i64 {
                        alerts.push(long_walk_alert(legs.len(), &format!("from {}", v.from.name)));
                    }
                    legs.push(BuiltLeg::Walk(w));
                }
                Leg::Transfer { from: a, to: b, dep, arr, stay, .. } => {
                    let mut w = walk_leg(pb::WalkKind::Transfer, Err(a), Err(b), ux(dep), ux(arr));
                    w.walk.official_min_s = self.tt.official_transfer(a, b).map(u32::from);
                    changes.push((legs.len(), a, b, stay as i64));
                    legs.push(BuiltLeg::Walk(w));
                }
                Leg::Ride { trip, date: d, from_pos, to_pos, stay_seated, onboard, .. } => {
                    mix(trip as u64);
                    mix(((d as u64) << 32) | ((from_pos as u64) << 16) | to_pos as u64);
                    legs.push(BuiltLeg::Ride(self.ride_leg(
                        trip,
                        d,
                        from_pos as usize,
                        to_pos as usize,
                        stay_seated,
                        onboard,
                        live,
                    )));
                }
            }
        }

        let (live_dep, live_arr) = (
            |r: &pb::RideLeg| r.from.as_ref()?.dep.map(i64::from),
            |r: &pb::RideLeg| r.to.as_ref()?.arr.map(i64::from),
        );
        for i in 0..legs.len() {
            let next_dep = match legs.get(i + 1) {
                Some(BuiltLeg::Ride(r)) => live_dep(r),
                _ => None,
            };
            let prev_arr = match i.checked_sub(1).and_then(|p| legs.get(p)) {
                Some(BuiltLeg::Ride(r)) => live_arr(r),
                _ => None,
            };
            let change = changes.iter().find(|c| c.0 == i);
            let stay = change.map_or(0, |c| c.3);
            let rode = legs[..i].iter().any(|l| matches!(l, BuiltLeg::Ride(_)));
            if let (Some(nd), Some(&(_, a, b, _)), BuiltLeg::Walk(w)) = (next_dep, change, &mut legs[i]) {
                let room = nd - prev_arr.unwrap_or(i64::from(w.walk.dep)) - margin as i64 - stay;
                if let Some(other) = self.fit_change_walk(w, a, b, room, profile, false, memo) {
                    *w = other;
                }
            }
            match &mut legs[i] {
                BuiltLeg::Walk(w) => {
                    if let Some(warning) = unsure_alert(w, Some(i), profile) {
                        alerts.push(warning);
                    }
                    if let Some(nd) = next_dep {
                        let (is_xfer, from_via, dur) = (
                            w.walk.kind() == pb::WalkKind::Transfer,
                            w.walk.kind() == pb::WalkKind::FromVia,
                            i64::from(w.walk.duration_s),
                        );
                        let start =
                            if from_via { i64::from(w.walk.dep) } else { prev_arr.unwrap_or(i64::from(w.walk.dep)) };
                        let m = if is_xfer || (from_via && rode) { margin as i64 } else { 0 };
                        let after = via_stays.iter().find(|v| v.0 == i).map_or(0, |v| v.1);
                        w.walk.slack_s = Some(wire::secs(nd - start - dur - m - stay - after));
                    }
                }
                BuiltLeg::Ride(r) => {
                    let mut warn = |sev, kind, text| alerts.push(alert(sev, kind, Some(i), text));
                    let title = r.line.as_ref().map_or_else(String::new, line_title);
                    let delay_s = r
                        .from
                        .as_ref()
                        .and_then(|f| f.dep.zip(f.aimed_dep))
                        .map_or(0, |(d, a)| i64::from(d) - i64::from(a));
                    if r.cancelled {
                        warn(
                            pb::AlertSeverity::Severe,
                            pb::AlertKind::Cancelled,
                            format!("{title} to {} is cancelled", r.headsign),
                        );
                    } else if delay_s >= 180 {
                        warn(
                            pb::AlertSeverity::Info,
                            pb::AlertKind::Delay,
                            format!("{title} is about {} min late", (delay_s as f32 / 60.0).round() as i32),
                        );
                    }
                    if let Some((from_call, q)) =
                        r.from.as_ref().filter(|f| f.planned_label.is_some()).and_then(|f| Some((f, f.quay.as_ref()?)))
                    {
                        let word = noun_word(q.noun());
                        let mut cap = word.to_string();
                        cap[..1].make_ascii_uppercase();
                        let text = match from_call.planned_label.as_deref().filter(|p| !p.is_empty()) {
                            Some(was) => {
                                format!("{cap} changed at {}: now {word} {} (was {was})", q.station_name, q.label)
                            }
                            None => format!("{cap} at {}: now {word} {}", q.station_name, q.label),
                        };
                        warn(pb::AlertSeverity::Warning, pb::AlertKind::PlatformChange, text);
                    }
                }
            }
        }

        let (walk_s, walk_m) = legs.iter().fold((0i64, 0u32), |(s, m), l| match l {
            BuiltLeg::Walk(w) => (s + i64::from(w.walk.duration_s), m + w.walk.distance_m),
            BuiltLeg::Ride(_) => (s, m),
        });
        let dep = match legs.first() {
            Some(BuiltLeg::Walk(w)) => i64::from(w.walk.dep),
            Some(BuiltLeg::Ride(r)) if r.onboard => ux(j.dep),
            Some(BuiltLeg::Ride(r)) => live_dep(r).unwrap_or(ux(j.dep)),
            None => ux(j.dep),
        };
        let arr = match legs.last() {
            Some(BuiltLeg::Walk(w)) => i64::from(w.walk.arr),
            Some(BuiltLeg::Ride(r)) => live_arr(r).unwrap_or(ux(j.arr)),
            None => ux(j.arr),
        };
        let legs = legs
            .into_iter()
            .map(|l| pb::Leg {
                kind: Some(match l {
                    BuiltLeg::Ride(r) => pb::leg::Kind::Ride(r),
                    BuiltLeg::Walk(w) => pb::leg::Kind::Walk(w.walk),
                }),
            })
            .collect::<Vec<pb::Leg>>();
        stays.extend(changes.iter().map(|c| (c.0, c.3)));
        let mut said = said::say(&legs, wire::ts(dep), wire::ts(arr), &stays);
        assess_transfers(&legs, &mut said, &mut alerts);
        pb::Journey {
            id: format!("{dep}-{arr}-{key:x}"),
            dep: wire::ts(dep),
            arr: wire::ts(arr),
            duration_s: wire::secs(arr - dep),
            transfers: j.transfers.into(),
            walk_s: wire::secs(walk_s),
            walk_m,
            said: Some(said),
            legs,
            alerts,
            outside: None,
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn fit_change_walk(
        &self,
        w: &wire::WalkOut,
        a: StopIdx,
        b: StopIdx,
        room: i64,
        profile: &WalkProfile,
        own_time: bool,
        memo: Option<&PlanMemo>,
    ) -> Option<wire::WalkOut> {
        if w.walk.approximate || w.drawn_s.is_none() || self.walk.is_none() {
            return None;
        }
        let too_long = i64::from(w.walk.duration_s) > room
            || w.drawn_s.is_some_and(|d| d > room && (own_time || d > i64::from(w.walk.duration_s)));
        if !too_long {
            return None;
        }
        let mut o = PlanMemo::walk_ends(
            memo,
            self,
            pb::WalkKind::Transfer,
            Err(a),
            Err(b),
            i64::from(w.walk.dep),
            i64::from(w.walk.arr),
            profile,
            Some(room.max(0) as f32),
        );
        if o.walk.approximate || o.drawn_s.is_none() {
            return None;
        }
        o.walk.official_min_s = w.walk.official_min_s;
        let d = o.drawn_s.unwrap();
        let dur = i64::from(o.walk.duration_s);
        if (d <= room || o.walk.official_min_s.is_none_or(|min| i64::from(min) > room))
            && (own_time || d < dur || (d > room && dur <= room))
        {
            set_walk_time(&mut o.walk, None, d);
        }
        Some(o)
    }

    fn range(&self, base: &Query, from: Secs, total: Secs, chunks: i32) -> Vec<Journey> {
        // A search is quicker whole than in pieces one after the other.
        let chunks = chunks.min(rayon::current_num_threads() as i32);
        let chunks = (chunks / (base.via.len().min(kante_raptor::MAX_VIA) as i32 + 1)).max(1);
        let step = total / chunks;
        let all: Vec<Journey> = (0..chunks)
            .into_par_iter()
            .flat_map_iter(|k| {
                let start = from + k * step + (k > 0) as i32;
                let end = if k + 1 == chunks { from + total } else { from + (k + 1) * step };
                self.router.plan(&Query { from: start, window: end - start, ..*base })
            })
            .collect();
        pareto_merge(all)
    }

    fn walk_between(&self, a: &WalkEnd, b: &WalkEnd, profile: &WalkProfile, max_s: Secs) -> Option<Secs> {
        let d = a.pos.dist_m(&b.pos);
        if d > max_s as f32 * profile.speed_mps {
            return None;
        }
        let secs = match self.walk.as_ref() {
            Some(w) => ends::walk_within(w, &a.end, &b.end, profile, Some(max_s as f32))?.secs.ceil() as Secs,
            None => (d * 1.35 / profile.speed_mps).ceil() as Secs,
        };
        (secs <= max_s).then_some(secs)
    }

    fn direct_walk(&self, from: &WalkEnd, to: &WalkEnd, start: i64, profile: &WalkProfile) -> Option<pb::Journey> {
        if !(1.0..=3500.0).contains(&from.pos.dist_m(&to.pos)) {
            return None;
        }
        let w = self.walk_leg(pb::WalkKind::Direct, from, to, start, start, profile);
        if w.walk.duration_s > 50 * 60 {
            return None;
        }
        let (dep, arr, dur, dist) = (w.walk.dep, w.walk.arr, w.walk.duration_s, w.walk.distance_m);
        Some(pb::Journey {
            id: format!("walk-{dep}-{arr}"),
            dep,
            arr,
            duration_s: dur,
            transfers: 0,
            walk_s: dur,
            walk_m: dist,
            said: Some(pb::JourneySaid { leave: dep, arrive: arr, ..Default::default() }),
            alerts: unsure_alert(&w, Some(0), profile).into_iter().collect(),
            legs: vec![pb::Leg { kind: Some(pb::leg::Kind::Walk(w.walk)) }],
            outside: None,
        })
    }

    pub fn plan(
        &self,
        req: &pb::PlanRequest,
        time: Option<Moment>,
        page: Option<Page>,
        wanted: Option<&Wanted>,
    ) -> Result<pb::PlanResponse, String> {
        const FARTHEST: Secs = 60 * 60;
        let (opt, nothing) = (wire::options(req.options.as_ref()), |r: &Result<pb::PlanResponse, String>| match r {
            Ok(p) => p.journeys.is_empty(),
            Err(e) => e == NO_STOP,
        });
        let asked = longest_walk(&opt);
        let first = self.plan_within(req, &opt, time, page, wanted, asked);
        if !nothing(&first) {
            return first;
        }
        let mut tried = far_reach(req.arrive_by, &profile_from(&opt), asked, asked);
        for reach in [2 * asked, FARTHEST] {
            if reach > tried && reach <= FARTHEST {
                tried = reach;
                let r = self.plan_within(req, &opt, time, page, wanted, reach);
                if !nothing(&r) {
                    return r;
                }
            }
        }
        first
    }

    /// A station origin marked exact means its published point on the map. Include the walk to the
    /// boarding platform without asking the caller for coordinates. Destinations keep station semantics.
    fn plan_end(&self, place: &pb::PlaceRef, to_here: bool) -> Result<Endpoint, String> {
        let mut end = self.resolve(&place.clone().into())?;
        if !to_here && place.exact {
            end.station = None;
        }
        Ok(end)
    }

    /// Works out ahead of the question what a trip from or to the places in it begins with.
    pub fn prepare(&self, req: &pb::PlanRequest, time: Option<Moment>) {
        let (opt, at) = (wire::options(req.options.as_ref()), time.unwrap_or_else(Moment::now));
        let (profile, reach) = (profile_from(&opt), longest_walk(&opt));
        let far = far_reach(req.arrive_by, &profile, reach, reach);
        let from = match &req.start {
            Some(pb::plan_request::Start::From(f)) => Some(f),
            _ => None,
        };
        for (place, to_here) in [(from, false), (req.to.as_ref(), true)] {
            if let Some(Ok(ep)) = place.map(|p| self.plan_end(p, to_here)) {
                self.reach_and_beyond(&ep, &profile, reach, far, to_here);
            }
        }
        self.router.prepare(at.service_time().0);
    }

    fn reach_and_beyond(
        &self,
        ep: &Endpoint,
        profile: &WalkProfile,
        reach: Secs,
        far: Secs,
        to_here: bool,
    ) -> (Arc<Reach>, Vec<(StopIdx, Secs)>) {
        if far <= reach {
            return (self.reach(ep, profile, reach, to_here), Vec::new());
        }
        let (near, wide) = self.reach_pair(ep, profile, reach, far, to_here);
        let beyond = wide
            .stops
            .iter()
            .copied()
            .filter(|&(s, _)| near.stops.binary_search_by_key(&s, |&(n, _)| n).is_err())
            .collect();
        (near, beyond)
    }

    fn served(&self, stops: &[(StopIdx, Secs)], days: &std::ops::RangeInclusive<Date>) -> bool {
        let tt = &self.tt;
        stops.iter().any(|&(s, _)| {
            tt.stop_patterns(s).iter().any(|&(p, _)| {
                let pat = &tt.patterns[p as usize];
                (pat.trips_off..pat.trips_off + pat.n_trips).any(|t| days.clone().any(|d| tt.trip_active(t, d)))
            })
        })
    }

    #[allow(clippy::too_many_arguments)]
    fn finish_journeys(
        &self,
        picked: &[&Journey],
        lw: &Leeway,
        from_end: &WalkEnd,
        to_end: &WalkEnd,
        from_st: Option<StationIdx>,
        to_st: Option<StationIdx>,
        profile: &WalkProfile,
        max_walk: Secs,
        arrive_limit: Option<i64>,
        vias: &[ViaEnd],
    ) -> Vec<pb::Journey> {
        let memo = PlanMemo::default();
        let mut out: Vec<pb::Journey> = picked
            .par_iter()
            .map(|j| {
                self.journey(
                    j,
                    lw.date,
                    from_end,
                    to_end,
                    from_st,
                    to_st,
                    profile,
                    lw.margin,
                    max_walk,
                    lw.live,
                    Some(&memo),
                    vias,
                )
            })
            .collect();
        if let Some(t) = arrive_limit {
            out.retain(|j| i64::from(j.arr) <= t);
        }
        keep_forward(&mut out);
        out
    }

    fn plan_within(
        &self,
        req: &pb::PlanRequest,
        opt: &wire::PlanOptions,
        time: Option<Moment>,
        pg: Option<Page>,
        wanted: Option<&Wanted>,
        reach: Secs,
    ) -> Result<pb::PlanResponse, String> {
        let (t0, tt, now) = (Instant::now(), &self.tt, Moment::now());
        let asked = match pg {
            Some(Page::Later(t) | Page::Earlier(t)) => t,
            None => time.unwrap_or(now),
        };
        let profile = profile_from(opt);
        let (margin, max_walk, live_arc) = (opt.transfer_margin_s.clamp(0, 1800), longest_walk(opt), self.live_view());
        let (live, far) = (live_arc.as_deref(), far_reach(req.arrive_by, &profile, reach, max_walk));
        let via_ep = req
            .via
            .iter()
            .map(|v| match &v.place {
                Some(p) => self.resolve(&p.clone().into()),
                None => self.resolve(&wire::PlaceRef { id: Some(v.station.clone()), ..Default::default() }),
            })
            .collect::<Result<Vec<_>, _>>()?;
        let to_ep = self.resolve(&req.to.clone().map(Into::into).unwrap_or_default())?;
        let onboard = match &req.start {
            Some(pb::plan_request::Start::Onboard(ob)) => Some(ob),
            _ => None,
        };
        let from_ep: Option<Result<Endpoint, String>> = onboard.is_none().then(|| match &req.start {
            Some(pb::plan_request::Start::From(f)) => self.plan_end(f, false),
            _ => Err("from is required".to_string()),
        });
        let same = |v: &Endpoint, e: &Endpoint| match v.station {
            Some(st) => e.station == Some(st) || e.place.id == v.place.id,
            None => v.pos.dist_m(&e.pos) < 10.0,
        };
        if via_ep.iter().any(|v| same(v, &to_ep) || matches!(&from_ep, Some(Ok(e)) if same(v, e))) {
            return Err("a via station or place is an end of the journey".into());
        }
        let ends = || match &from_ep {
            Some(Ok(ep)) => {
                let (e, a) = rayon::join(
                    || self.reach_and_beyond(&to_ep, &profile, reach, far, true),
                    || self.reach_and_beyond(ep, &profile, reach, far, false),
                );
                (e, Some(a))
            }
            _ => (self.reach_and_beyond(&to_ep, &profile, reach, far, true), None),
        };
        let (((egress, far_egress), access), via_reach) = if via_ep.is_empty() {
            (ends(), Vec::new())
        } else {
            rayon::join(ends, || {
                via_ep
                    .iter()
                    .map(|ep| {
                        rayon::join(
                            || self.reach_and_beyond(ep, &profile, reach, far, true),
                            || self.reach_and_beyond(ep, &profile, reach, far, false),
                        )
                    })
                    .collect()
            })
        };
        let to_end = WalkEnd { name: to_ep.place.name.clone(), pos: to_ep.pos, stop: None, end: egress.end.clone() };
        let via_ends: Vec<ViaEnd> = via_ep
            .iter()
            .zip(&via_reach)
            .zip(&req.via)
            .map(|((ep, ((to, _), (on, _))), v)| {
                let mk = |e: &End| WalkEnd { name: ep.place.name.clone(), pos: ep.pos, stop: None, end: e.clone() };
                ViaEnd { to: mk(&to.end), from: mk(&on.end), station: ep.station, stay: i64::from(v.stay_s) }
            })
            .collect();
        let places_near = |j: usize| {
            via_ep[j].station.is_none()
                && via_ep[j + 1].station.is_none()
                && self.walk_between(&via_ends[j].from, &via_ends[j + 1].to, &profile, reach).is_some()
        };
        if (0..via_ends.len().saturating_sub(1)).any(places_near) {
            return Err("two via places in a row are within walking distance of each other: give them as one via with both stays".into());
        }
        let (first_walk, last_walk) = if via_ends.is_empty() {
            (None, None)
        } else {
            rayon::join(
                || match (&from_ep, &access, via_ends.first()) {
                    (Some(Ok(ep)), Some((a, _)), Some(v)) => {
                        let start =
                            WalkEnd { name: ep.place.name.clone(), pos: ep.pos, stop: None, end: a.end.clone() };
                        self.walk_between(&start, &v.to, &profile, far)
                    }
                    _ => None,
                },
                || via_ends.last().and_then(|v| self.walk_between(&v.from, &to_end, &profile, far)),
            )
        };
        if egress.stops.is_empty() && far_egress.is_empty() && last_walk.is_none() {
            return Err(NO_STOP.into());
        }
        let n_via = via_ep.len();
        let via: Vec<kante_raptor::Via> = via_ep
            .iter()
            .zip(&via_reach)
            .zip(&req.via)
            .enumerate()
            .map(|(j, ((ep, ((to, _), (on, _))), v))| kante_raptor::Via {
                stops: ep.station.map_or(&[][..], |st| &tt.stations[st as usize].stops[..]),
                stay: v.stay_s as Secs,
                arrive: &to.stops,
                leave: &on.stops,
                from_origin: first_walk.filter(|&w| j == 0 && w <= reach),
                to_dest: last_walk.filter(|&w| j + 1 == n_via && w <= reach),
            })
            .collect();
        let via_wide_buf: Vec<[Vec<(StopIdx, Secs)>; 2]> = via_reach
            .iter()
            .map(|((to, far_to), (on, far_on))| {
                [to.stops.iter().chain(far_to).copied().collect(), on.stops.iter().chain(far_on).copied().collect()]
            })
            .collect();
        let via_wide: Vec<kante_raptor::Via> = via
            .iter()
            .zip(&via_wide_buf)
            .enumerate()
            .map(|(j, (v, w))| kante_raptor::Via {
                arrive: &w[0],
                leave: &w[1],
                from_origin: first_walk.filter(|_| j == 0),
                to_dest: last_walk.filter(|_| j + 1 == n_via),
                ..*v
            })
            .collect();
        let via_far = via_reach.iter().any(|((_, a), (_, b))| !a.is_empty() || !b.is_empty())
            || first_walk.is_some_and(|w| w > reach)
            || last_walk.is_some_and(|w| w > reach);
        let far_via = |j: &Journey| {
            j.legs
                .iter()
                .any(|l| matches!(*l, Leg::ToVia { dep, arr, .. } | Leg::FromVia { dep, arr, .. } if arr - dep > reach))
        };
        let egress_wide: Vec<(StopIdx, Secs)> = egress
            .stops
            .iter()
            .copied()
            .chain(far_egress.iter().map(|&(s, secs)| (s, secs + LONG_WALK_SAVES)))
            .collect();
        let (stays, through) = (via.iter().map(|v| v.stay).sum::<Secs>(), !via.is_empty());
        let latest = if through { self.last_time() + live.map_or(0, |l| l.max_delay().max(0)) } else { 0 };
        let plain_day = asked.service_time().0;
        let days =
            |from: i64, to: i64| if through { served_days(from, to, latest) } else { plain_day - 1..=plain_day + 2 };
        let to_served = |d: &std::ops::RangeInclusive<Date>| {
            (
                self.served(&egress.stops, d) || last_walk.is_some_and(|w| w <= reach),
                self.served(&far_egress, d) || last_walk.is_some_and(|w| w > reach),
            )
        };
        // Not without a via: working them out takes longer than such a search gains.
        let rides = through.then(|| {
            let bounds = |egress: &[_], via: &[_]| self.router.ride_bounds(self.footpaths_for(&profile), egress, via);
            rayon::join(|| bounds(&egress.stops, &via), || bounds(&egress_wide, &via_wide))
        });
        let rides = |wide: bool| rides.as_ref().map(|(near, far)| if wide { &**far } else { &**near });
        let mut query = Query {
            date: 0,
            from: 0,
            window: 0,
            max_arr: None,
            access: &[],
            access_late: &[],
            egress: &egress.stops,
            onboard: None,
            footpaths: self.footpaths_for(&profile),
            walk_speed: profile.speed_mps,
            transfer_margin: margin,
            max_walk: max_walk.min(1500),
            max_transfers: opt.max_transfers.unwrap_or(u8::MAX).min(kante_raptor::MAX_RIDES as u8 - 1),
            modes: opt.modes,
            live,
            via: &via,
            rides: None,
            known: &[],
            eve: None,
        };

        if let Some(ob) = onboard {
            let (trip, tdate) = crate::answers::onboard_of(self, ob).map_err(|s| s.message)?;
            let (t, stops) = (time.unwrap_or(now).unix(), self.trip_stops(trip));
            let next = match ob.next_seq.map(|s| s.min(u16::MAX as u32) as usize) {
                Some(s) if (1..stops.len()).contains(&s) => s,
                _ => (1..stops.len())
                    .find(|&p| self.live_arr(trip, tdate, p, live) >= t)
                    .ok_or("that trip has already finished")?,
            };
            let at = t.min(self.live_arr(trip, tdate, next, live));
            let ((qdate, qsecs), ahead) = (time::from_unix(at), 16 * 3600);
            let (to_near, to_far) = to_served(&days(at, at + ahead as i64));
            (query.date, query.from, query.onboard) =
                (qdate, qsecs, Some(Onboard { trip, date: tdate, next_pos: next as u16 }));
            let journeys =
                long_walk_search(&[], &far_egress, &far_via, to_near, to_far || (to_near && via_far), |wide| {
                    let q = Query { rides: rides(wide), ..query };
                    let q = if wide { Query { egress: &egress_wide, via: &via_wide, ..q } } else { q };
                    if through {
                        by_day(&q, qsecs, ahead, latest, |q| self.router.plan(q))
                    } else {
                        self.router.plan(&q)
                    }
                });
            let here = &tt.stops[stops[next] as usize];
            let from_place = pb::Place {
                id: format!("coord:{:.6},{:.6}", here.pos.lat_deg(), here.pos.lon_deg()),
                kind: pb::PlaceKind::Coord as i32,
                name: format!(
                    "On board {} to {}",
                    line_title(&self.line_badge(trip)),
                    tt.str(tt.trips[trip as usize].headsign)
                ),
                pos: Some(wire::ll_of(here.pos)),
                ..Default::default()
            };
            let from_end =
                WalkEnd { name: from_place.name.clone(), pos: here.pos, stop: None, end: End::exact(here.pos, None) };
            let (mut near_n, mut long_n) = (0, 0);
            let shown: Vec<&Journey> = journeys
                .iter()
                .filter(|j| {
                    let n = if matches!(j.legs.last(), Some(Leg::Egress { from, .. }) if is_far(&far_egress, *from))
                        || far_via(j)
                    {
                        &mut long_n
                    } else {
                        &mut near_n
                    };
                    *n += 1;
                    *n <= 6
                })
                .collect();
            let lw = Leeway {
                date: qdate,
                footpaths: query.footpaths,
                speed: profile.speed_mps,
                margin,
                modes: query.modes,
                live,
                access: &[],
                egress: &egress.stops,
            };
            let journeys = self.finish_journeys(
                &shown,
                &lw,
                &from_end,
                &to_end,
                None,
                to_ep.station,
                &profile,
                max_walk,
                None,
                &via_ends,
            );
            return Ok(pb::PlanResponse {
                from: Some(from_place),
                to: Some(to_ep.place),
                journeys,
                walk_only: None,
                earlier: None,
                later: None,
                took_ms: t0.elapsed().as_secs_f64() * 1e3,
                realtime: live.is_some(),
                choice: None,
            });
        }

        let from_ep: Endpoint = from_ep.ok_or("from is required")??;
        let (access, far_access) =
            access.unwrap_or_else(|| self.reach_and_beyond(&from_ep, &profile, reach, far, false));
        let from_end =
            WalkEnd { name: from_ep.place.name.clone(), pos: from_ep.pos, stop: None, end: access.end.clone() };
        query.access = &access.stops;
        let access_wide: Vec<(StopIdx, Secs)> = access.stops.iter().chain(&far_access).copied().collect();
        let access_late: Vec<Secs> =
            access.stops.iter().map(|_| 0).chain(far_access.iter().map(|_| LONG_WALK_SAVES)).collect();

        enum Dir {
            After(i64),
            Before(i64),
            ArriveBy(i64),
        }
        let dir = match pg {
            Some(Page::Later(t)) => Dir::After(t.unix()),
            Some(Page::Earlier(t)) => Dir::Before(t.unix()),
            None if req.arrive_by => Dir::ArriveBy(asked.unix()),
            None => Dir::After(asked.unix()),
        };
        let back = if matches!(dir, Dir::ArriveBy(_)) { stays } else { 0 };
        let days = match dir {
            Dir::After(t) => days(t, t + 48 * 3600 + 1),
            Dir::Before(t) => days(t - 14 * 3600, t + 2 * 3600),
            Dir::ArriveBy(t) => days(t - (14 * 3600 + back) as i64, t - back as i64),
        };
        let (to_near, to_far) = to_served(&days);
        let (from_near, from_far) = (
            self.served(&access.stops, &days) || first_walk.is_some_and(|w| w <= reach),
            self.served(&far_access, &days) || first_walk.is_some_and(|w| w > reach),
        );
        let search_near = to_near && from_near;
        let search_wide = (to_far && (from_near || from_far)) || (from_far && to_near) || (search_near && via_far);
        let run_q = |q: &Query, wide: bool, from: Secs, total: Secs, chunks: i32| {
            let q = Query { rides: rides(wide), ..*q };
            let q = if wide {
                Query { access: &access_wide, access_late: &access_late, egress: &egress_wide, via: &via_wide, ..q }
            } else {
                q
            };
            if through {
                by_day(&q, from, total, latest, |q| self.range(q, q.from, total, chunks))
            } else {
                self.range(&q, from, total, chunks)
            }
        };
        let search = |q: &Query, from: Secs, total: Secs, chunks: i32| {
            long_walk_search(&far_access, &far_egress, &far_via, search_near, search_wide, |wide| {
                run_q(q, wide, from, total, chunks)
            })
        };

        const WANT: usize = 6;
        let is_long = |j: &Journey| {
            matches!(j.legs.first(), Some(Leg::Access { to, .. }) if is_far(&far_access, *to))
                || matches!(j.legs.last(), Some(Leg::Egress { from, .. }) if is_far(&far_egress, *from))
                || far_via(j)
        };
        let (mut picked, mut qdate) = (Vec::new(), 0);
        if search_near || search_wide {
            match dir {
                Dir::After(t) => {
                    let (d, s) = time::from_unix(t);
                    (qdate, query.date) = (d, d);
                    let (mut near_4h, mut wide_4h) = (None, None);
                    picked = long_walk_search(&far_access, &far_egress, &far_via, search_near, search_wide, |wide| {
                        let r = run_q(&query, wide, s, 4 * 3600, 4);
                        if wide {
                            wide_4h = Some(r.clone());
                        } else {
                            near_4h = Some(r.clone());
                        }
                        r
                    });
                    let safe = picked.iter().filter(|j| j.dep <= s + 4 * 3600 - 1800).count();
                    if picked.iter().filter(|j| j.dep <= s + 4 * 3600 - 1800 && !is_long(j)).count() >= 3 {
                        picked.truncate(safe.max(1).min(picked.len()));
                    } else {
                        picked =
                            long_walk_search(&far_access, &far_egress, &far_via, search_near, search_wide, |wide| {
                                let mut all =
                                    if wide { wide_4h.clone() } else { near_4h.clone().or_else(|| wide_4h.clone()) }
                                        .unwrap_or_default();
                                all.extend(run_q(&query, wide, s + 4 * 3600 + 1, 12 * 3600 - 1, 3));
                                pareto_merge(all)
                            });
                    }
                    for hours in [16, 32] {
                        if !picked.is_empty() {
                            break;
                        }
                        let (d, s) = time::from_unix(t + hours * 3600);
                        (qdate, query.date) = (d, d);
                        picked = search(&query, s + 1, 16 * 3600, 4);
                    }
                }
                Dir::Before(t) | Dir::ArriveBy(t) => {
                    let by_arrival = matches!(dir, Dir::ArriveBy(_));
                    for total in [4 * 3600, 14 * 3600] {
                        let (d, s) = time::from_unix(t - (total + back) as i64);
                        (qdate, query.date) = (d, d);
                        let (limit, tail) = (s + total + back, if by_arrival { 0 } else { 2 * 3600 });
                        query.max_arr = by_arrival.then_some(limit);
                        picked = search(&query, s, total + tail, if tail > 0 { 6 } else { 4 })
                            .into_iter()
                            .filter(|j| if by_arrival { j.arr <= limit } else { j.dep <= limit })
                            .collect();
                        if picked.iter().filter(|j| !is_long(j)).count() >= 3 {
                            break;
                        }
                    }
                }
            }
        }

        let backwards = matches!(dir, Dir::Before(_) | Dir::ArriveBy(_));
        let (mut long, mut near): (Vec<Journey>, Vec<Journey>) = picked.into_iter().partition(is_long);
        let cut = |js: &mut Vec<Journey>| {
            if backwards {
                drop(js.drain(..js.len().saturating_sub(WANT)));
            } else {
                js.truncate(WANT);
            }
        };
        cut(&mut near);
        match (backwards, near.first(), near.last()) {
            (false, _, Some(last)) => long.retain(|j| j.dep <= last.dep),
            (true, Some(first), _) => long.retain(|j| j.dep >= first.dep),
            _ => {}
        }
        cut(&mut long);
        let rescue = !matches!(dir, Dir::ArriveBy(_));
        let ((mut picked, near_pages), (long, long_pages)) = (page(near, rescue), page(long, rescue));
        let pages = near_pages.or(long_pages);
        picked.extend(long);
        picked.sort_by_key(|j| (j.dep, j.arr, j.transfers));
        let refs: Vec<&Journey> = picked.iter().collect();
        let lw = Leeway {
            date: qdate,
            footpaths: query.footpaths,
            speed: profile.speed_mps,
            margin,
            modes: query.modes,
            live,
            access: &access.stops,
            egress: &egress.stops,
        };
        let arrive_limit = match dir {
            Dir::ArriveBy(t) => Some(t),
            _ => None,
        };
        let mut journeys = self.finish_journeys(
            &refs,
            &lw,
            &from_end,
            &to_end,
            from_ep.station,
            to_ep.station,
            &profile,
            max_walk,
            arrive_limit,
            &via_ends,
        );
        let start = match dir {
            Dir::After(t) => t,
            Dir::Before(t) | Dir::ArriveBy(t) => journeys.last().map_or(t, |j| i64::from(j.dep)),
        };
        if let Some(rides) = wanted.filter(|_| pg.is_none()).and_then(|w| w.rides.as_ref()) {
            let ends = restore::Ends {
                from: (&from_end, from_ep.station),
                to: (&to_end, to_ep.station),
                access: [&access.stops, &far_access],
                egress: [&egress.stops, &far_egress],
                vias: &via_ends,
                walks: via_reach
                    .iter()
                    .map(|((to, far_to), (on, far_on))| {
                        [[to.stops.as_slice(), far_to.as_slice()], [on.stops.as_slice(), far_on.as_slice()]]
                    })
                    .collect(),
                direct: (first_walk, last_walk),
                profile: &profile,
            };
            if let Some(j) = self.put_together(rides, &ends, &lw) {
                let own = self.journey(
                    &j,
                    qdate,
                    &from_end,
                    &to_end,
                    from_ep.station,
                    to_ep.station,
                    &profile,
                    margin,
                    max_walk,
                    live,
                    None,
                    &via_ends,
                );
                let of = crate::choose::rides_of(&own);
                journeys.retain(|j| crate::choose::rides_of(j) != of);
                journeys.push(own);
            }
        }
        let walk_only =
            (pg.is_none() && via.is_empty()).then(|| self.direct_walk(&from_end, &to_end, start, &profile)).flatten();
        Ok(pb::PlanResponse {
            from: Some(from_ep.place),
            to: Some(to_ep.place),
            journeys,
            walk_only,
            earlier: pages.map(|(first, _)| format!("e:{}", time::to_unix(qdate, first) - 60)),
            later: pages.map(|(_, last)| format!("l:{}", time::to_unix(qdate, last) + 60)),
            took_ms: t0.elapsed().as_secs_f64() * 1e3,
            realtime: live.is_some(),
            choice: None,
        })
    }

    pub fn walk_direct(&self, req: &pb::WalkRequest, time: Option<Moment>) -> Result<pb::Walk, String> {
        let opt = wire::options(req.options.as_ref());
        let (profile, now) = (profile_from(&opt), time.unwrap_or_else(Moment::now).unix());
        let (from_r, to_r): (wire::PlaceRef, wire::PlaceRef) =
            (req.from.clone().map(Into::into).unwrap_or_default(), req.to.clone().map(Into::into).unwrap_or_default());
        let end = |r: &wire::PlaceRef| -> Result<WalkEnd, String> {
            if let Some(q) = r.quay.as_deref().filter(|q| !q.is_empty()) {
                return Ok(self.stop_end(*self.quays_of(q).first().ok_or_else(|| format!("unknown quay {q}"))?));
            }
            let p = self.resolve(r)?;
            let end = match (p.station, r.exact, self.walk.as_ref()) {
                (_, _, None) => End::exact(p.pos, None),
                (_, true, Some(w)) => End::free(w, p.pos, &profile),
                (Some(_), false, Some(w)) => End::station(w, p.pos, &profile),
                (None, false, Some(_)) => self.place_end(p.pos, &profile),
            };
            Ok(WalkEnd { name: p.place.name.clone(), pos: p.pos, stop: None, end })
        };
        let (mut ea, eb) = (end(&from_r)?, end(&to_r)?);
        walkable(&ea.pos, &eb.pos)?;
        if let (Some(deg), None) = (from_r.heading.filter(|d| d.is_finite()), ea.stop) {
            ea.end.heading = Some(kante_walk::Heading { at: ea.pos, deg: deg.rem_euclid(360.0) });
        }
        let limit = req.limit_s.filter(|l| l.is_finite() && *l >= 0.0);
        if let (Some(room), Some(sa), Some(sb)) = (limit, ea.stop, eb.stop) {
            let mut w = self.walk_leg(pb::WalkKind::Direct, &ea, &eb, now, now, &profile);
            let footpath = self.footpaths_for(&profile).get(sa, sb);
            if let Some((v, f)) = footpath {
                set_walk_time(&mut w.walk, Some(now), walk_secs(v as f32, f as f32, profile.speed_mps).ceil() as i64);
                w.walk.official_min_s = self.tt.official_transfer(sa, sb).map(u32::from);
            }
            let mut out =
                self.fit_change_walk(&w, sa, sb, room as i64, &profile, footpath.is_none(), None).unwrap_or(w);
            out.walk.kind = pb::WalkKind::Direct as i32;
            return Ok(out.walk);
        }
        Ok(self.walk_leg_within(pb::WalkKind::Direct, &ea, &eb, now, now, &profile, limit).walk)
    }
}

pub fn longest_walk(o: &wire::PlanOptions) -> Secs {
    (o.max_walk_min.clamp(1.0, 90.0) * 60.0) as Secs
}
pub fn far_reach(arrive_by: bool, profile: &WalkProfile, reach: Secs, longest_walk: Secs) -> Secs {
    if arrive_by || profile.wheelchair || profile.is_step_free() || reach > longest_walk {
        reach
    } else {
        (2 * reach).min(FARTHEST_REACH)
    }
}
fn walkable(a: &LatLon, b: &LatLon) -> Result<(), String> {
    match a.dist_m(b) {
        d if d <= LONGEST_WALK_M => Ok(()),
        d => Err(format!(
            "too far to walk: {:.1} km as the crow flies (at most {:.0} km)",
            d / 1000.0,
            LONGEST_WALK_M / 1000.0
        )),
    }
}

fn pareto_merge(mut all: Vec<Journey>) -> Vec<Journey> {
    keep_best(&mut all);
    all
}

fn long_walk_search(
    far_access: &[(StopIdx, Secs)],
    far_egress: &[(StopIdx, Secs)],
    far_via: &dyn Fn(&Journey) -> bool,
    near: bool,
    wide: bool,
    mut search: impl FnMut(bool) -> Vec<Journey>,
) -> Vec<Journey> {
    if !wide {
        return if near { search(false) } else { Vec::new() };
    }
    let (mut handicapped, mut long) = (search(true), Vec::new());
    handicapped.retain_mut(|j| {
        let mut far = far_via(j);
        if let Some(Leg::Access { to, dep, .. }) = j.legs.first_mut() {
            if is_far(far_access, *to) {
                (*dep, j.dep, far) = (*dep + LONG_WALK_SAVES, j.dep + LONG_WALK_SAVES, true);
            }
        }
        if let Some(Leg::Egress { from, arr, .. }) = j.legs.last_mut() {
            if is_far(far_egress, *from) {
                (*arr, j.arr, far) = (*arr - LONG_WALK_SAVES, j.arr - LONG_WALK_SAVES, true);
            }
        }
        if far {
            long.push(j.clone());
        }
        !far
    });
    if long.is_empty() {
        handicapped
    } else {
        with_long_walks(if near { search(false) } else { Vec::new() }, long)
    }
}

fn served_days(from: i64, to: i64, latest: Secs) -> std::ops::RangeInclusive<Date> {
    first_day(from, latest).min(time::from_unix(from).0 - 1)..=time::from_unix(to).0 + 2
}

fn first_day(from: i64, latest: Secs) -> Date {
    let mut d = time::from_unix(from).0;
    while from <= time::to_unix(d - 1, latest) {
        d -= 1;
    }
    d
}

fn via_dates(from: i64, to: i64, latest: Secs) -> std::ops::RangeInclusive<Date> {
    first_day(from, latest) + 1..=time::from_unix(to).0 + 1
}

fn by_day(q: &Query, from: Secs, total: Secs, latest: Secs, search: impl Fn(&Query) -> Vec<Journey>) -> Vec<Journey> {
    let (start, mut all, mut eve) = (time::to_unix(q.date, 0), Vec::new(), true);
    for date in via_dates(start + from as i64, start + (from + total) as i64, latest) {
        let by = (time::to_unix(date, 0) - start) as Secs;
        // The search before knew all trips but those of the day after. Unless one of its eve, unknown here, was in the way, a
        // journey it did not find rides on those: it arrives after `new` (an hour early for live data).
        let new = if eve { i64::MIN } else { time::to_unix(date + 1, 0) - start - 3600 };
        let mut known: Vec<_> = all
            .iter()
            .map(|j: &Journey| {
                (j.dep - by, if i64::from(j.arr) < new { Secs::MIN / 2 } else { j.arr - by }, j.transfers)
            })
            .collect();
        known.sort_unstable_by(|a, b| b.cmp(a));
        let on_eve = AtomicBool::new(false);
        let mut found = search(&Query {
            date,
            from: from - by,
            max_arr: q.max_arr.map(|t| t - by),
            known: &known,
            eve: Some(&on_eve),
            ..*q
        });
        eve = on_eve.into_inner();
        found.iter_mut().for_each(|j| shift(j, by));
        all.append(&mut found);
    }
    keep_best(&mut all);
    all
}

fn shift(j: &mut Journey, by: Secs) {
    (j.dep, j.arr) = (j.dep + by, j.arr + by);
    for leg in &mut j.legs {
        let (Leg::Access { dep, arr, .. }
        | Leg::Ride { dep, arr, .. }
        | Leg::Transfer { dep, arr, .. }
        | Leg::Egress { dep, arr, .. }
        | Leg::ToVia { dep, arr, .. }
        | Leg::FromVia { dep, arr, .. }) = leg;
        (*dep, *arr) = (*dep + by, *arr + by);
    }
}

fn keep_best(all: &mut Vec<Journey>) {
    all.sort_by_key(|j| (j.dep, j.arr, j.transfers));
    let dominated = |a: &Journey| {
        all.iter().any(|b| {
            b.dep >= a.dep
                && b.arr <= a.arr
                && b.transfers <= a.transfers
                && (b.dep > a.dep || b.arr < a.arr || b.transfers < a.transfers)
        })
    };
    let mut keep = all.iter().map(|j| !dominated(j)).collect::<Vec<_>>().into_iter();
    all.retain(|_| keep.next().unwrap_or(true));
    all.dedup_by(|a, b| (a.dep, a.arr, a.transfers) == (b.dep, b.arr, b.transfers));
}

fn with_long_walks(near: Vec<Journey>, long: Vec<Journey>) -> Vec<Journey> {
    let worth = |j: &Journey| {
        !near
            .iter()
            .any(|k| j.dep - k.dep < LONG_WALK_SAVES && (j.dep - k.dep).max(0) + (k.arr - j.arr) < LONG_WALK_SAVES)
    };
    let mut all: Vec<Journey> = long.into_iter().filter(worth).collect();
    all.extend(near);
    all.sort_by_key(|j| (j.dep, j.arr, j.transfers));
    all
}

/// Assess the actual alighting and boarding calls, including live platform changes.
/// Only a single transfer directly between rides can be measured through a station.
fn assess_transfers(legs: &[pb::Leg], said: &mut pb::JourneySaid, alerts: &mut Vec<pb::JourneyAlert>) {
    use pb::leg::Kind;
    for (pair, c) in said.rides.windows(2).zip(&mut said.changes) {
        let i = pair[0].last_leg as usize + 1;
        if pair[1].first_leg as usize != i + 1 {
            continue;
        }
        let (Some(Kind::Ride(a)), Some(Kind::Walk(w)), Some(Kind::Ride(b))) =
            (&legs[i - 1].kind, &legs[i].kind, &legs[i + 1].kind)
        else {
            continue;
        };
        if w.kind() != pb::WalkKind::Transfer {
            continue;
        }
        let (Some(off), Some(on)) = (&a.to, &b.from) else { continue };
        let (Some(arr), Some(dep)) = (off.arr, on.dep) else { continue };
        let level = c.level();
        let spare = c.spare_s.unwrap_or_default();
        let to_name = w.to.as_ref().map_or("", |t| t.name.as_str());
        let room = i64::from(dep) - i64::from(arr) - i64::from(c.stay_s);
        let mut warn = |sev, kind, text| alerts.push(alert(sev, kind, Some(i), text));
        if level == pb::ChangeLevel::Missed {
            warn(
                pb::AlertSeverity::Severe,
                pb::AlertKind::MissedConnection,
                format!("You will miss this change at {to_name} with the current delays"),
            );
        } else if level == pb::ChangeLevel::Tight {
            let left = if spare < 0 { String::new() } else { format!(": {spare} s to spare after walking") };
            warn(pb::AlertSeverity::Warning, pb::AlertKind::TightChange, format!("Tight change at {to_name}{left}"));
        } else if let Some(off) = w.official_min_s.filter(|&o| room < i64::from(o)) {
            warn(
                pb::AlertSeverity::Info,
                pb::AlertKind::TightChange,
                format!(
                    "Change at {to_name} is shorter than the official minimum ({} min)",
                    (off as f32 / 60.0).ceil() as u32
                ),
            );
        }
        if c.station_walk.is_none() && w.approximate {
            warn(
                pb::AlertSeverity::Info,
                pb::AlertKind::Other,
                format!("Walking time for the change at {to_name} is estimated (path not mapped)"),
            );
        }
    }
}

fn unsure_alert(w: &wire::WalkOut, leg: Option<usize>, profile: &WalkProfile) -> Option<pb::JourneyAlert> {
    (w.unsure_end && (profile.wheelchair || profile.is_step_free())).then(|| {
        let (start, end) = match (w.walk.approx_start.is_some(), w.walk.approx_end.is_some()) { (false, false) => (true, true), ends => ends };
        let (from_name, to_name) = (w.walk.from.as_ref().map_or("", |p| p.name.as_str()), w.walk.to.as_ref().map_or("", |p| p.name.as_str()));
        let at = match (w.walk.kind(), start, end) {
            (pb::WalkKind::Transfer, _, _) => format!("for the change at {to_name}"),
            (_, true, true) if from_name != to_name => format!("at {from_name} and at {to_name}"),
            (_, true, _) => format!("at {from_name}"),
            _ => format!("at {to_name}"),
        };
        let msg = format!(
            "No step-free way is known {at}: this walk is guessed there (through a building, onto another floor, across a track, or across ground with no mapped way)"
        );
        alert(pb::AlertSeverity::Warning, pb::AlertKind::Other, leg, msg)
    })
}

fn keep_forward(journeys: &mut Vec<pb::Journey>) {
    let before = journeys.len();
    journeys.retain(runs_forward);
    if journeys.len() < before {
        eprintln!("plan: {} of {before} journeys left out: a time before the one before it", before - journeys.len());
    }
}

fn runs_forward(j: &pb::Journey) -> bool {
    let mut arrived = i64::MIN;
    for leg in &j.legs {
        match &leg.kind {
            Some(pb::leg::Kind::Walk(w)) => {
                let (dep, arr) = (i64::from(w.dep), i64::from(w.arr));
                if dep < arrived || arr < dep {
                    return false;
                }
                if w.kind() != pb::WalkKind::Transfer {
                    arrived = arrived.max(arr);
                }
            }
            Some(pb::leg::Kind::Ride(r)) => {
                let mut times: Vec<i64> = Vec::new();
                if !r.onboard {
                    times.extend(r.from.as_ref().and_then(|c| c.dep).map(i64::from));
                }
                for c in r.intermediate.iter().filter(|c| !c.skipped) {
                    times.extend(c.arr.map(i64::from));
                    times.extend(c.dep.map(i64::from));
                }
                times.extend(r.to.as_ref().and_then(|c| c.arr).map(i64::from));
                if times.first().is_some_and(|&t| t < arrived) || times.windows(2).any(|w| w[1] < w[0]) {
                    return false;
                }
                if let Some(&t) = times.last() {
                    arrived = t;
                }
            }
            None => {}
        }
    }
    j.dep <= j.arr
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Page {
    Later(Moment),
    Earlier(Moment),
}

impl Page {
    pub fn parse(p: &str) -> Result<Page, String> {
        let at =
            |t: &str| -> Result<Moment, String> { Ok(Moment::try_from(t.parse::<i64>().map_err(|_| "bad page")?)?) };
        if let Some(t) = p.strip_prefix("l:") {
            Ok(Page::Later(at(t)?))
        } else if let Some(t) = p.strip_prefix("e:") {
            Ok(Page::Earlier(at(t)?))
        } else {
            Err("bad page".into())
        }
    }
}

fn page(mut picked: Vec<Journey>, rescue: bool) -> (Vec<Journey>, Option<(Secs, Secs)>) {
    let Some(best) = picked.iter().min_by_key(|j| (j.arr - j.dep, j.transfers)).map(|j| (j.arr - j.dep, j.transfers))
    else {
        return (picked, None);
    };
    let keep = |j: &Journey| j.transfers <= best.1 || (j.arr - j.dep) as f32 <= best.0 as f32 * 1.5 + 600.0;
    let first_arr = picked.iter().map(|j| j.arr).min().unwrap_or(0);
    let rescued = (rescue && !picked.iter().any(|j| keep(j) && j.arr == first_arr))
        .then(|| picked.iter().filter(|j| j.arr == first_arr).min_by_key(|j| (j.transfers, -j.dep)).cloned())
        .flatten();
    picked.retain(keep);
    let pages = picked.first().map(|f| (f.dep, picked.last().map_or(f.dep, |l| l.dep)));
    if let Some(r) = rescued {
        let at = picked.partition_point(|j| (j.dep, j.arr) <= (r.dep, r.arr));
        picked.insert(at, r);
    }
    (picked, pages)
}

// ------------------------------------------------------------------ leeway (other ways & change stops)

pub struct Leeway<'a> {
    pub date: Date,
    pub footpaths: &'a Footpaths,
    pub speed: f32,
    pub margin: Secs,
    pub modes: u16,
    pub live: Option<&'a dyn LiveView>,
    pub access: &'a [(StopIdx, Secs)],
    pub egress: &'a [(StopIdx, Secs)],
}

impl App {
    fn live_arr(&self, trip: TripIdx, date: Date, pos: usize, live: Option<&dyn LiveView>) -> i64 {
        time::to_unix(date, self.tt.arr(trip, pos))
            + live.and_then(|l| l.trip(date, trip)).map_or(0, |l| l.arr_delay_at(pos)) as i64
    }
    fn live_dep(&self, trip: TripIdx, date: Date, pos: usize, live: Option<&dyn LiveView>) -> i64 {
        time::to_unix(date, self.tt.dep(trip, pos))
            + live.and_then(|l| l.trip(date, trip)).map_or(0, |l| l.dep_delay_at(pos)) as i64
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const H: Secs = 3600;
    const M: Secs = 60;

    #[test]
    fn exact_station_start_includes_the_walk_from_the_published_position() {
        let pos = kante_core::geo::LatLon::from_deg(46.948, 7.439);
        let mut tt = kante_core::Timetable::default();
        tt.stations.push(kante_core::Station {
            gtfs_id: "one".into(),
            name: "Station".into(),
            pos,
            didok: 0,
            stops: vec![],
            weight: 0,
            modes: 0,
        });
        let app = App::bare(tt);
        let mut place = pb::PlaceRef { id: Some("st:one".into()), exact: true, ..Default::default() };
        let from = app.plan_end(&place, false).unwrap();
        assert_eq!((from.pos, from.station), (pos, None));
        assert_eq!(app.plan_end(&place, true).unwrap().station, Some(0));
        place.exact = false;
        assert_eq!(app.plan_end(&place, false).unwrap().station, Some(0));
    }

    fn j(dep: Secs, arr: Secs, transfers: u8) -> Journey {
        Journey { dep, arr, transfers, legs: vec![] }
    }
    fn main_page(picked: &[Journey]) -> (Vec<Journey>, Option<(Secs, Secs)>) {
        let best =
            picked.iter().min_by_key(|j| (j.arr - j.dep, j.transfers)).map(|j| (j.arr - j.dep, j.transfers)).unwrap();
        let kept: Vec<Journey> = picked
            .iter()
            .filter(|j| j.transfers <= best.1 || (j.arr - j.dep) as f32 <= best.0 as f32 * 1.5 + 600.0)
            .cloned()
            .collect();
        let pages = kept.first().map(|f| (f.dep, kept.last().unwrap().dep));
        (kept, pages)
    }
    fn pt(name: &str) -> Option<pb::WalkPoint> {
        Some(pb::WalkPoint { name: name.into(), pos: Some(pb::Coord::default()), quay: None })
    }

    #[test]
    fn walkable_distance_and_step_free_unsure_alert() {
        let bern = LatLon::from_deg(46.949, 7.439);
        assert!(walkable(&bern, &bern).is_ok() && walkable(&bern, &LatLon::from_deg(46.885, 7.494)).is_ok());
        assert!(walkable(&bern, &LatLon::from_deg(46.758, 7.628)).unwrap_err().starts_with("too far to walk"));
        assert!(walkable(&LatLon::from_deg(46.210, 6.142), &LatLon::from_deg(47.565, 9.379)).is_err());
        let leg = |kind: pb::WalkKind, s: Option<u32>, e: Option<u32>| wire::WalkOut {
            walk: pb::Walk {
                kind: kind as i32,
                from: pt("Home"),
                to: pt("Bern, Zytglogge"),
                approximate: s.is_none() && e.is_none(),
                approx_start: s,
                approx_end: e,
                ..Default::default()
            },
            unsure_end: true,
            drawn_s: None,
        };
        let wc = WalkProfile::step_free(1.0);
        for (kind, s, e, want) in [
            (pb::WalkKind::Access, None, Some(3), "known at Bern, Zytglogge:"),
            (pb::WalkKind::Access, Some(1), None, "known at Home:"),
            (pb::WalkKind::Egress, Some(1), None, "known at Home:"),
            (pb::WalkKind::Direct, Some(1), Some(3), "known at Home and at Bern, Zytglogge:"),
            (pb::WalkKind::Access, None, None, "known at Home and at Bern, Zytglogge:"),
        ] {
            assert!(unsure_alert(&leg(kind, s, e), Some(0), &wc).unwrap().text.contains(want));
        }
        assert!(unsure_alert(&leg(pb::WalkKind::Access, None, Some(3)), Some(0), &WalkProfile::normal(1.0)).is_none());
    }

    #[test]
    fn later_days_know_what_earlier_ones_found() {
        let fp = kante_core::Footpaths::default();
        for on_eve in [true, false] {
            let (asked, found) = (std::cell::RefCell::new(Vec::new()), j(23 * H, 24 * H + 10 * M, 1));
            let q = Query::new(20_500, 22 * H, &[], &[], &fp);
            by_day(&q, 22 * H, 4 * H, 30 * H, |q| {
                asked.borrow_mut().push(q.known.to_vec());
                if asked.borrow().len() > 1 {
                    return Vec::new();
                }
                q.eve.unwrap().store(on_eve, std::sync::atomic::Ordering::Relaxed);
                vec![found.clone()]
            });
            let sooner = if on_eve { 10 * M } else { Secs::MIN / 2 };
            assert_eq!(asked.into_inner(), [vec![], vec![(-H, sooner, 1)]]);
        }
    }

    #[test]
    fn long_walk_rules_and_search() {
        let (jn, times) = (
            |dep: Secs, arr: Secs| j(dep, arr, 0),
            |js: &[Journey]| js.iter().map(|j| (j.dep, j.arr)).collect::<Vec<_>>(),
        );
        let got = |near: &[Journey], long: &[Journey]| times(&with_long_walks(near.to_vec(), long.to_vec()));
        let (bus, walk, before) = (
            jn(23 * H + 26 * M, 29 * H + 26 * M),
            jn(22 * H + 26 * M, 24 * H + 10 * M),
            jn(21 * H + 26 * M, 22 * H + 10 * M),
        );
        assert_eq!(got(std::slice::from_ref(&bus), std::slice::from_ref(&walk)), times(&[walk.clone(), bus.clone()]));
        assert_eq!(
            got(&[before.clone(), bus.clone()], std::slice::from_ref(&walk)),
            times(&[before, walk.clone(), bus.clone()])
        );
        let near = [jn(9 * H + 55 * M, 11 * H)];
        assert_eq!(got(&near, &[jn(10 * H + 5 * M, 10 * H + 59 * M)]), times(&near));
        assert_eq!(
            got(&near, &[jn(10 * H + 15 * M, 10 * H + 45 * M)]),
            vec![(9 * H + 55 * M, 11 * H), (10 * H + 15 * M, 10 * H + 45 * M)]
        );
        assert_eq!(got(&[jn(10 * H, 11 * H)], &[jn(7 * H, 10 * H + 50 * M)]), vec![(10 * H, 11 * H)]);
        assert_eq!(got(&[jn(19 * H, 20 * H)], &[jn(19 * H + 20 * M, 22 * H)]), vec![(19 * H, 20 * H)]);
        assert_eq!(got(&[], std::slice::from_ref(&walk)), times(&[walk]));

        let (far_a, far_e, asked) = ([(8, 1500)], [(9, 1500)], std::cell::RefCell::new(Vec::new()));
        let jleg = |from: StopIdx, dep: Secs, to: StopIdx, arr: Secs| Journey {
            dep,
            arr,
            transfers: 0,
            legs: vec![Leg::Access { to: from, dep, arr: dep + 600 }, Leg::Egress { from: to, dep: arr - 600, arr }],
        };
        let run = |near: &[Journey], handicapped: &[Journey]| {
            asked.borrow_mut().clear();
            let far_via =
                |j: &Journey| j.legs.iter().any(|l| matches!(*l, Leg::ToVia { dep, arr, .. } if arr - dep > 1200));
            long_walk_search(&far_a, &far_e, &far_via, true, true, |wide| {
                asked.borrow_mut().push(wide);
                if wide {
                    handicapped.to_vec()
                } else {
                    near.to_vec()
                }
            })
        };
        let near = [jleg(1, 9 * H + 25 * M, 2, 11 * H), jleg(1, 9 * H + 55 * M, 2, 11 * H + 20 * M)];
        assert_eq!((run(&near, &near), asked.borrow().clone()), (near.to_vec(), vec![true]));
        let handicapped = [jleg(8, 9 * H + 30 * M, 2, 11 * H), near[1].clone()];
        assert_eq!((run(&near, &handicapped), asked.borrow().clone()), (near.to_vec(), vec![true, false]));
        let bus = jleg(1, 23 * H + 26 * M, 2, 29 * H + 26 * M);
        let got = run(std::slice::from_ref(&bus), &[jleg(1, 22 * H + 26 * M, 9, 24 * H + 40 * M), bus.clone()]);
        assert_eq!(times(&got), vec![(22 * H + 26 * M, 24 * H + 10 * M), (23 * H + 26 * M, 29 * H + 26 * M)]);
        assert_eq!(got[0].legs[1], Leg::Egress { from: 9, dep: 24 * H + 30 * M, arr: 24 * H + 10 * M });
        let got = run(&[], &[jleg(8, 9 * H, 2, 11 * H)]);
        assert_eq!(
            (got[0].dep, got[0].legs[0]),
            (9 * H + 30 * M, Leg::Access { to: 8, dep: 9 * H + 30 * M, arr: 9 * H + 10 * M })
        );
        let mut via = jleg(1, 22 * H + 26 * M, 2, 24 * H + 40 * M);
        via.legs.insert(1, Leg::ToVia { via: 0, from: 3, dep: 23 * H, arr: 23 * H + 25 * M });
        let got = run(std::slice::from_ref(&bus), &[via.clone(), bus.clone()]);
        assert_eq!(
            (times(&got), asked.borrow().clone()),
            (vec![(via.dep, via.arr), (bus.dep, bus.arr)], vec![true, false])
        );
    }

    fn transfer_timetable() -> Timetable {
        let mk_stop = |id: &str, station: u32, pos: LatLon| Stop {
            gtfs_id: id.into(),
            sloid: String::new(),
            station,
            pos,
            label: String::new(),
            sectors: String::new(),
            precision: Precision::Edge,
            compass: -1,
            access: QuayAccess::Unknown,
            modes: 0,
        };
        let mut tt = Timetable {
            start_date: 0,
            n_days: 1,
            service_words: 1,
            strings: ["", "t1", "t2"].into_iter().collect(),
            ..Timetable::default()
        };
        for (n, id) in ["q", "b", "c"].into_iter().enumerate() {
            let p = LatLon::from_deg(46.949 + 0.009 * n as f64, 7.439);
            tt.stations.push(Station {
                gtfs_id: id.into(),
                name: id.into(),
                pos: p,
                didok: 0,
                stops: vec![n as u32],
                weight: 1,
                modes: 0,
            });
            tt.stops.push(mk_stop(id, n as u32, p));
        }
        tt.agencies = vec![Agency { gtfs_id: "a".into(), name: "A".into() }];
        tt.lines = vec![Line {
            gtfs_route_id: "1".into(),
            name: "1".into(),
            category: String::new(),
            mode: Mode::Bus,
            route_type: 0,
            agency: 0,
        }];
        tt.patterns = vec![Pattern { line: 0, stops_off: 0, n_stops: 3, trips_off: 0, n_trips: 2 }];
        (tt.pattern_stops, tt.pattern_flags) = (vec![0, 1, 2].into(), vec![0; 3].into());
        let trip = |gtfs_id| Trip {
            pattern: 0,
            service: 0,
            headsign: 0,
            short_name: 0,
            gtfs_id,
            sjyid: 0,
            flags: 0,
            headway_s: 0,
            pad: 0,
        };
        tt.trips = vec![trip(1), trip(2)].into();
        tt.set_times(&[590, 600, 610, 600, 610, 620].iter().flat_map(|m| [m * 60, m * 60]).collect::<Vec<i32>>());
        tt.service_bits = vec![0b1, 0b1].into();
        (tt.stop_pattern_off, tt.stop_patterns) = (vec![0, 1, 2, 3].into(), vec![(0, 0), (0, 1), (0, 2)]);
        tt
    }

    fn transfer_with_egress(app: &App, profile: &WalkProfile) -> pb::Journey {
        let date = app.tt.start_date;
        let ride = |trip, dep, arr| Leg::Ride {
            trip,
            date,
            from_pos: 0,
            to_pos: 1,
            dep,
            arr,
            stay_seated: false,
            onboard: false,
        };
        let legs = vec![
            ride(0, 590 * M, 600 * M),
            Leg::Transfer { from: 1, to: 0, dep: 600 * M, arr: 603 * M, var_m: 0, fix_s: 180, stay: 60 },
            ride(1, 607 * M, 617 * M),
            Leg::Egress { from: 1, dep: 617 * M, arr: 622 * M },
        ];
        let journey = Journey { dep: 590 * M, arr: 622 * M, transfers: 1, legs };
        app.journey(&journey, date, &app.stop_end(0), &app.stop_end(2), None, None, profile, 90, 1200, None, None, &[])
    }

    #[test]
    fn station_transfer_without_a_model_keeps_the_margin_and_both_notices() {
        let mut tt = transfer_timetable();
        tt.set_times(&[590, 600, 610, 607, 617, 627].iter().flat_map(|m| [m * M; 2]).collect::<Vec<_>>());
        tt.official_transfers.push(OfficialTransfer { from: 1, to: 0, secs: 390 });
        let out = transfer_with_egress(&App::bare(tt), &WalkProfile::normal(1.3));
        let Some(pb::leg::Kind::Walk(w)) = &out.legs[1].kind else { panic!() };
        assert_eq!((w.slack_s, w.official_min_s, w.approximate), (Some(90), Some(390), true));
        let c = &out.said.as_ref().unwrap().changes[0];
        assert_eq!((c.spare_s, c.level(), c.station_walk.as_ref()), (Some(180), pb::ChangeLevel::Ok, None));
        let notices: Vec<_> =
            out.alerts.iter().filter(|a| a.leg == Some(1)).map(|a| (a.kind(), a.severity())).collect();
        assert_eq!(
            notices,
            [(pb::AlertKind::TightChange, pb::AlertSeverity::Info), (pb::AlertKind::Other, pb::AlertSeverity::Info),]
        );
    }

    #[test]
    fn via_dates_shift_and_cut_stay_walks() {
        let mon = time::date_from_ymd(2026, 12, 14).unwrap();
        let t = time::to_unix(mon, 10 * H);
        assert_eq!(
            (via_dates(t, t + 4 * 3600, 34 * H), via_dates(t, t + 4 * 3600, 34 * H - 1)),
            (mon..=mon + 1, mon + 1..=mon + 1)
        );
        assert_eq!(
            (via_dates(t, t + 16 * 3600, 30 * H), served_days(t, t + 16 * 3600, 30 * H)),
            (mon + 1..=mon + 2, mon - 1..=mon + 3)
        );
        let wed = time::to_unix(mon + 2, 9 * 60);
        assert_eq!((first_day(wed, 48 * H + 600), via_dates(wed, wed + 3600, 48 * H + 600)), (mon, mon + 1..=mon + 3));
        assert_eq!((served_days(wed, wed, 48 * H + 600), first_day(wed, 48 * H + 539)), (mon..=mon + 4, mon + 1));
        let (sat, mon_dst) = (time::date_from_ymd(2027, 3, 27).unwrap(), time::date_from_ymd(2027, 3, 29).unwrap());
        let at = time::to_unix(mon_dst, 9 * 60);
        assert_eq!((first_day(at, 47 * H + 600), served_days(at, at, 0)), (sat, mon_dst - 1..=mon_dst + 2));

        let by = (time::to_unix(sat + 1, 0) - time::to_unix(sat, 0)) as Secs;
        assert_eq!(by, 23 * H);
        let mut k = Journey { legs: vec![Leg::Egress { from: 0, dep: H, arr: 2 * H }], ..j(0, 2 * H, 1) };
        shift(&mut k, by);
        assert_eq!(
            k,
            Journey { legs: vec![Leg::Egress { from: 0, dep: 24 * H, arr: 25 * H }], ..j(23 * H, 25 * H, 1) }
        );
        let mut all =
            vec![j(9 * H, 23 * H, 1), k.clone(), j(9 * H, 23 * H, 2), j(9 * H, 23 * H, 1), j(8 * H, 23 * H, 1)];
        keep_best(&mut all);
        assert_eq!(all, [j(9 * H, 23 * H, 1), k]);

        let app = App::bare(transfer_timetable());
        let end = |name: &str, p: LatLon| WalkEnd { name: name.into(), pos: p, stop: None, end: End::exact(p, None) };
        let pb_pos = app.tt.stops[1].pos;
        let vias2 = [
            ViaEnd { to: end("hut", pb_pos), from: end("hut", pb_pos), station: None, stay: 60 },
            ViaEnd { to: end("b", pb_pos), from: end("b", pb_pos), station: Some(1), stay: 240 },
        ];
        let ride = |trip, from_pos: u16, dep, arr| Leg::Ride {
            trip,
            date: 0,
            from_pos,
            to_pos: from_pos + 1,
            dep,
            arr,
            stay_seated: false,
            onboard: false,
        };
        let shape = |hut: Secs| {
            let legs = vec![
                ride(0, 0, 590 * M, 600 * M),
                Leg::ToVia { via: 0, from: 1, dep: 600 * M, arr: hut },
                Leg::FromVia { via: 0, to: 1, dep: 36154, arr: 36300 },
                ride(1, 1, 610 * M, 620 * M),
            ];
            let j_in = Journey { dep: 590 * M, arr: 620 * M, transfers: 1, legs };
            let j = app.journey(
                &j_in,
                0,
                &end("q", pb_pos),
                &end("c", pb_pos),
                None,
                None,
                &WalkProfile::normal(1.3),
                60,
                1200,
                None,
                None,
                &vias2,
            );
            let w = j
                .legs
                .iter()
                .find_map(|l| match &l.kind {
                    Some(pb::leg::Kind::Walk(w)) if w.kind() == pb::WalkKind::FromVia => Some(w.clone()),
                    _ => None,
                })
                .unwrap();
            (w, runs_forward(&j))
        };
        let (w, kept) = shape(36090);
        assert!(
            kept && w.slack_s
                == Some(wire::secs(time::to_unix(0, 610 * M) - i64::from(w.dep) - i64::from(w.duration_s) - 60 - 240))
        );
        assert!(!shape(36270).1);
    }

    #[test]
    fn paging_and_rescue_behaviour() {
        let all = vec![
            j(22 * H + 12 * M, 30 * H + 35 * M, 3),
            j(30 * H + 38 * M, 34 * H + 19 * M, 1),
            j(31 * H, 34 * H + 50 * M, 1),
        ];
        assert_eq!(page(all.clone(), true), (all.clone(), main_page(&all).1));
        for all in [
            vec![j(7 * H + 50 * M, 11 * H, 2), j(8 * H, 9 * H, 0), j(8 * H + 10 * M, 12 * H, 2), j(9 * H, 10 * H, 0)],
            vec![j(3 * H, 6 * H + 21 * M, 2), j(5 * H, 6 * H + 21 * M, 1)],
        ] {
            assert_eq!(page(all.clone(), true), main_page(&all));
        }
        assert_eq!(
            page(vec![j(H, 6 * H, 3), j(2 * H, 6 * H, 2), j(6 * H + 30 * M, 7 * H, 0)], true).0,
            vec![j(2 * H, 6 * H, 2), j(6 * H + 30 * M, 7 * H, 0)]
        );

        let (x, y, z) =
            (j(8 * H, 11 * H, 2), j(8 * H + 30, 11 * H + 30 * M, 1), j(10 * H + 30 * M, 11 * H + 45 * M, 0));
        let all = vec![x.clone(), y.clone(), z.clone()];
        let (main_shown, main_pages) = main_page(&all);
        assert_eq!((main_shown, page(all.clone(), true)), (vec![z.clone()], (vec![x.clone(), z.clone()], main_pages)));
        let earlier = page(all.iter().filter(|j| j.dep <= main_pages.unwrap().0 - 60).cloned().collect(), true).0;
        assert!(earlier.contains(&x) && earlier.contains(&y));
        assert_eq!((page(all.clone(), false), page(all, false).0), (main_page(&[x, y, z.clone()]), vec![z]));
    }

    #[test]
    fn after_4h_to_16h_fallback_merges_pareto_and_covers_final_second() {
        let d = time::from_unix(Moment::now().unix()).0;
        let mut tt = transfer_timetable();
        (tt.start_date, tt.n_days, tt.service_bits) = (d - 1, 5, vec![u64::MAX].into());
        tt.patterns = vec![
            Pattern { line: 0, stops_off: 0, n_stops: 2, trips_off: 0, n_trips: 1 },
            Pattern { line: 0, stops_off: 0, n_stops: 2, trips_off: 1, n_trips: 3 },
        ];
        tt.pattern_stops = vec![0, 2].into();
        tt.pattern_flags = vec![0, 0].into();
        tt.stop_pattern_off = vec![0, 2, 2, 4].into();
        tt.stop_patterns = vec![(0, 0), (1, 0), (0, 1), (1, 1)];
        let trip = |pattern, gtfs_id| Trip {
            pattern,
            service: 0,
            headsign: 0,
            short_name: 0,
            gtfs_id,
            sjyid: 0,
            headway_s: 0,
            flags: 0,
            pad: 0,
        };
        tt.strings = ["", "slow-4h", "fast-later", "second-later", "edge-16h"].into_iter().collect();
        tt.trips = vec![trip(0, 1), trip(1, 2), trip(1, 3), trip(1, 4)].into();
        tt.set_times(
            &[
                7 * H + 30 * M,
                12 * H + 30 * M,
                12 * H,
                12 * H + 20 * M,
                13 * H,
                13 * H + 30 * M,
                23 * H,
                23 * H + 20 * M,
            ]
            .into_iter()
            .flat_map(|t| [t, t])
            .collect::<Vec<_>>(),
        );
        let (app, at) = (App::bare(tt), Moment::try_from(time::to_unix(d, 7 * H)).unwrap());
        let pref = |id: &str| pb::PlaceRef { id: Some(id.into()), ..Default::default() };
        let req = pb::PlanRequest {
            start: Some(pb::plan_request::Start::From(pref("st:q"))),
            to: Some(pref("st:c")),
            ..Default::default()
        };
        let deps: Vec<u32> = app.plan(&req, Some(at), None, None).unwrap().journeys.iter().map(|j| j.dep).collect();
        assert_eq!(
            deps,
            vec![
                wire::ts(time::to_unix(d, 12 * H)),
                wire::ts(time::to_unix(d, 13 * H)),
                wire::ts(time::to_unix(d, 23 * H))
            ]
        );
    }
}
