//! Journey planning, walk leg geometry, and journey leeway (other ways & change stops).

use crate::moment::{Instant, Moment};
use crate::state::{level_f, App, Endpoint, LazyReach, Reach, ACCESS_BUFFER_S};
use crate::{pb, said, wire};
use kante_core::{
    time::{self, Date, Secs},
    *,
};
use kante_link::ends::{self, End};
use kante_raptor::{Journey, Leg, Onboard, Query};
use kante_walk::StepKind;
use rayon::prelude::*;
use rustc_hash::{FxHashMap, FxHashSet};
use std::sync::{atomic::AtomicBool, Arc, OnceLock};

pub mod restore;
use restore::Wanted;

const LONG_WALK_SAVES: Secs = 30 * 60;
const FARTHEST_REACH: Secs = 90 * 60;
const LONGEST_WALK_M: f32 = 20_000.0;
/// See `Ground`: nobody gets to read this.
const SHORT: &str = "not all of the data is loaded yet";
const NO_STOP: &str = "no public transport stop within walking distance of the destination";
const NEAR_WALK_S: i64 = 300;
const CHANGE_WALK_S: i64 = 120;
const COMFORT_S: i64 = 120;
pub const LAST_SLACK_S: i64 = 240;
pub const MAX_VIA_STAY_S: u32 = 12 * 3600;
const PER_GROUP: usize = 3;
const GROUPS: usize = 5;

pub fn profile_from(o: &wire::PlanOptions) -> WalkProfile {
    WalkProfile {
        speed_mps: if o.walk_speed.is_finite() { o.walk_speed.clamp(0.4, 3.0) } else { DEFAULT_SPEED_MPS },
        stairs: o.stairs,
        escalators: o.escalators && !o.wheelchair,
        lifts: true,
        wheelchair: o.wheelchair,
        hills: o.hills,
        backwards: false,
        at: None,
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

fn step_kind(k: StepKind) -> pb::WalkStepKind {
    use pb::WalkStepKind as W;
    match k {
        StepKind::Depart => W::Depart,
        StepKind::Walk => W::Walk,
        StepKind::Cross => W::Cross,
        StepKind::StairsUp => W::StairsUp,
        StepKind::StairsDown => W::StairsDown,
        StepKind::EscalatorUp => W::EscalatorUp,
        StepKind::EscalatorDown => W::EscalatorDown,
        StepKind::Lift => W::Lift,
        StepKind::RampUp => W::RampUp,
        StepKind::RampDown => W::RampDown,
        StepKind::Enter => W::Enter,
        StepKind::Exit => W::Exit,
        StepKind::Platform => W::Platform,
        StepKind::Arrive => W::Arrive,
    }
}

fn door_kind(s: &str) -> pb::DoorKind {
    use pb::DoorKind as D;
    match s {
        "main" => D::Main,
        "yes" => D::Yes,
        "shop" => D::Shop,
        "home" => D::Home,
        "staircase" => D::Staircase,
        "service" => D::Service,
        "exit" => D::Exit,
        "emergency" => D::Emergency,
        "garage" => D::Garage,
        "private" => D::Private,
        "addr" => D::Address,
        _ => D::Unspecified,
    }
}

fn cover_kind(s: &str) -> pb::CoverKind {
    match s {
        "arcade" => pb::CoverKind::Arcade,
        "passage" => pb::CoverKind::Passage,
        "underpass" => pb::CoverKind::Underpass,
        "indoors" => pb::CoverKind::Indoors,
        _ => pb::CoverKind::Unspecified,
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
    hills: u8,
    limit: Option<u32>,
}

#[derive(Default)]
struct PlanMemo {
    stations: crate::stations::Measurements,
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
            hills: profile.hills as u8,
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

fn arrive_quay_text(q: &pb::Quay) -> String {
    let mut text = match (q.noun(), q.label.is_empty()) {
        (_, true) | (pb::QuayNoun::Stop | pb::QuayNoun::Edge | pb::QuayNoun::Unspecified, _) => {
            format!("Arrive at the stop {}", q.station_name)
        }
        (noun, false) => format!("Arrive at {} {}", noun_word(noun), q.label),
    };
    if let Some(sec) = q.sectors.as_ref().filter(|_| !q.label.is_empty()) {
        text.push_str(&format!(", sector {sec}"));
    }
    if let Some(side) = &q.side {
        text.push_str(&format!(" — {}", side.text));
    }
    if let Some(l) = q.level.filter(|l| *l != 0.0) {
        let lvl = if l.fract() == 0.0 { format!("{}", l as i32) } else { format!("{l}") };
        text.push_str(&format!(" (level {lvl})").replace('-', "−"));
    }
    text
}

impl App {
    fn stop_end(&self, s: StopIdx) -> WalkEnd {
        let stop = &self.tt.stops[s as usize];
        let railish = Mode::Rail.bit() | Mode::Metro.bit() | Mode::RackRail.bit() | Mode::Funicular.bit();
        let snap = self.snap(s);
        let end = match self.walk.as_ref() {
            Some(w) => End::stop(w, self.doors.as_ref(), stop.pos, snap, stop.modes & railish != 0),
            None => End::exact(stop.pos, snap),
        };
        WalkEnd { name: self.stop_name(s).to_string(), pos: stop.pos, stop: Some(s), end }
    }

    fn walk_door(&self, door: u32) -> Option<pb::WalkDoor> {
        let ix = self.doors.as_ref()?;
        let (pos, kind, addr, wc_code) = ix.door_meta(door)?;
        let wc = match wc_code {
            DOOR_WC_YES => pb::Wheelchair::Yes,
            DOOR_WC_NO => pb::Wheelchair::No,
            DOOR_WC_LIMITED => pb::Wheelchair::Limited,
            _ => pb::Wheelchair::Unspecified,
        };
        Some(pb::WalkDoor {
            pos: Some(wire::ll_of(pos)),
            kind: door_kind(kind.as_str()) as i32,
            addr: (!addr.is_empty()).then_some(addr),
            wheelchair: wc as i32,
        })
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
        let can_cache = self.walk.is_some()
            && self.guess == 1.0
            && a.end.heading.is_none()
            && matches!(kind, pb::WalkKind::Access | pb::WalkKind::Egress | pb::WalkKind::Transfer | pb::WalkKind::Direct);
        let cache_key = can_cache.then(|| crate::state::WalkCacheKey {
            kind: kind as u8,
            from_pos: a.pos,
            from_stop: a.stop,
            from_name: a.name.clone(),
            to_pos: b.pos,
            to_stop: b.stop,
            to_name: b.name.clone(),
            profile: WalkProfile { at: None, ..*profile },
            limit: limit.map(f32::to_bits),
        });
        let closed = if can_cache {
            self.walk.as_ref().map_or_else(|| Arc::from([]), |w| w.closed_ways(profile.at))
        } else {
            Arc::from([])
        };
        if let Some(ref key) = cache_key {
            if let Some(mut hit) = self.walk_cache.lock().get(key, &closed) {
                let dur = if kind == pb::WalkKind::Direct {
                    hit.drawn_s.unwrap_or(i64::from(hit.walk.duration_s))
                } else {
                    (arr - dep).max(0)
                };
                set_walk_time(&mut hit.walk, Some(dep), dur);
                return hit;
            }
        }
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
        if let Some(g) = &self.ground {
            let d = a.pos.dist_m(&b.pos);
            if d < 5000.0 {
                let mut way = BBox::around(a.pos, 50.0);
                for p in [BBox::around(b.pos, 50.0).min, BBox::around(b.pos, 50.0).max] {
                    way.extend(&p);
                }
                g.covers_walk(&way);
                if d < 800.0 {
                    g.covers_detail(&way);
                }
            }
        }
        match self.walk.as_ref().and_then(|w| ends::walk_within(w, &a.end, &b.end, profile, limit)) {
            Some(w) => {
                let d = ends::draw(self.doors.as_ref(), &a.end, &b.end, &w);
                let (p, shift, last_v) = (&w.path, d.head, d.geometry.len().saturating_sub(1) as u32);
                leg.geometry = wire::path_ll(&d.geometry);
                leg.levels = d.levels.iter().map(|l| pb::Floor { level: level_f(*l) }).collect();
                (leg.approx_start, leg.approx_end, leg.network) =
                    (d.approx_start, d.approx_end, Some(pb::Range { from: d.head, to: d.path_end }));
                leg.door = w.to.door.and_then(|o| self.walk_door(o));
                leg.start_door = w.from.door.and_then(|o| self.walk_door(o));
                leg.no_step_free_door = b.end.no_step_free_door;
                (unsure_end, drawn_s) = (w.from.unsure || w.to.unsure, Some(w.secs.ceil() as i64));
                leg.covered = p
                    .covered
                    .iter()
                    .map(|&(v0, v1, c)| pb::Covered {
                        kind: cover_kind(c.as_str()) as i32,
                        from: v0 + shift,
                        to: v1 + shift,
                    })
                    .collect();
                let n_steps = p.steps.len();
                leg.steps = p
                    .steps
                    .iter()
                    .enumerate()
                    .map(|(i, s)| pb::WalkStep {
                        kind: step_kind(s.kind) as i32,
                        text: s.text.clone(),
                        dist_m: s.dist_m.round() as u32,
                        dur_s: walk_secs(s.cost.var_m, s.cost.fix_s, speed).round() as u32,
                        name: (!s.name.is_empty()).then(|| s.name.clone()),
                        level: level_f(s.level),
                        to_level: level_f(s.to_level).filter(|_| s.to_level != s.level),
                        from: if i == 0 { 0 } else { s.from + shift },
                        to: if i + 1 == n_steps { last_v } else { s.to + shift },
                    })
                    .collect();
                if let Some(last) = leg.steps.last_mut().filter(|s| s.kind() == pb::WalkStepKind::Arrive) {
                    if let Some(q) = leg.to.as_ref().and_then(|t| t.quay.as_ref()) {
                        last.text = arrive_quay_text(q);
                    }
                    if let Some(d) = leg.door.as_ref() {
                        last.text = match (&d.addr, d.kind()) {
                            (Some(a), _) => format!("Arrive at the entrance, {a}"),
                            (None, pb::DoorKind::Main) => "Arrive at the main entrance".into(),
                            _ => "Arrive at the entrance".into(),
                        };
                    }
                }
                (leg.distance_m, leg.climb_m, leg.descent_m, leg.closed_m) = (
                    w.dist_m.round() as u32,
                    p.climb_m.round() as u32,
                    p.descent_m.round() as u32,
                    p.closed_m.round() as u32,
                );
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
                    set_walk_time(&mut leg, Some(dep), (d * 1.35 * self.guess / speed).ceil() as i64);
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
        let out = wire::WalkOut { walk: leg, unsure_end, drawn_s };
        if let Some(key) = cache_key {
            if !self.short() && !out.walk.approximate {
                let mut bb = BBox::around(a.pos, 60.0);
                let b2 = BBox::around(b.pos, 60.0);
                bb.extend(&b2.min);
                bb.extend(&b2.max);
                let deps = self.walk.as_ref().and_then(|w| w.hours_in_bbox(&bb)).map(Into::into);
                self.walk_cache.lock().put(key, closed, deps, out.clone());
            }
        }
        out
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
        flatter: bool,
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
        let mut unsure_changes = Vec::new();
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
                if let Some(other) = self.change_walk(w, a, b, room, margin as i64, profile, flatter, false, memo) {
                    *w = other;
                }
            }
            match &mut legs[i] {
                BuiltLeg::Walk(w) => {
                    if let Some(warning) = unsure_alert(w, Some(i), profile) {
                        if w.walk.kind() == pb::WalkKind::Transfer {
                            unsure_changes.push((i, alerts.len()));
                        }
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
        assess_transfers(self.stations.as_ref(), &legs, profile, &mut said, &mut alerts, memo);
        // The station search uses the same step-free or wheelchair requirement
        // as the warning. It accepts only complete routes without relaxations.
        // Remove in reverse so pending warning indices stay valid.
        for (i, warning) in unsure_changes.into_iter().rev() {
            let verified = said
                .rides
                .iter()
                .zip(&said.changes)
                .any(|(r, c)| r.last_leg as usize + 1 == i && c.station_walk.is_some());
            if verified {
                alerts.remove(warning);
            }
        }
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
    fn change_walk(
        &self,
        w: &wire::WalkOut,
        a: StopIdx,
        b: StopIdx,
        room: i64,
        margin: i64,
        profile: &WalkProfile,
        flatter: bool,
        own_time: bool,
        memo: Option<&PlanMemo>,
    ) -> Option<wire::WalkOut> {
        if w.walk.approximate || w.drawn_s.is_none() || self.walk.is_none() {
            return None;
        }
        let walk = |hills: HillsPref, limit: Option<f32>| {
            let prof = WalkProfile { hills, ..*profile };
            let mut o = PlanMemo::walk_ends(
                memo,
                self,
                pb::WalkKind::Transfer,
                Err(a),
                Err(b),
                i64::from(w.walk.dep),
                i64::from(w.walk.arr),
                &prof,
                limit,
            );
            o.walk.official_min_s = w.walk.official_min_s;
            if let (true, Some(d)) = (own_time, o.drawn_s) {
                set_walk_time(&mut o.walk, None, d);
            }
            o
        };
        let (routed, limit) =
            (|o: &wire::WalkOut| !o.walk.approximate && o.drawn_s.is_some(), Some(room.max(0) as f32));
        let fit = |hills: HillsPref| Some(walk(hills, limit)).filter(routed).map(|o| as_drawn(o, room));
        let too_long = |o: &wire::WalkOut| {
            i64::from(o.walk.duration_s) > room
                || o.drawn_s.is_some_and(|d| d > room && (own_time || d > i64::from(o.walk.duration_s)))
        };
        let untight = (said::TIGHT_S - margin).max(0);
        match profile.hills {
            HillsPref::Avoid => {
                let quick = walk(HillsPref::Normal, limit);
                if !routed(&quick) {
                    return too_long(w).then(|| fit(HillsPref::Avoid)).flatten();
                }
                match avoid_choice(&quick, w, room, untight) {
                    AvoidChoice::Flatter(f) => Some(retimed(w.clone(), i64::from(quick.walk.duration_s), f)),
                    AvoidChoice::AsItIs => None,
                    AvoidChoice::Quicker => Some(as_drawn(quick, room)),
                }
            }
            hills => {
                let fitted = too_long(w).then(|| fit(hills)).flatten();
                let base = fitted.as_ref().unwrap_or(w);
                if hills == HillsPref::Normal && flatter && base.walk.climb_m >= 5 {
                    let flat = walk(HillsPref::Avoid, None);
                    if let Some(f) = flatter_way(base, &flat, room, untight.max(60), 5) {
                        return Some(retimed(flat, i64::from(base.walk.duration_s), f));
                    }
                }
                fitted
            }
        }
    }

    fn range(&self, base: &Query, from: Secs, total: Secs, chunks: i32) -> Vec<Journey> {
        if base.via.is_empty() && base.onboard.is_none() && total > 0 && rayon::current_num_threads() == 1 {
            return self.router.plan_forward(&Query { from, window: total, ..*base }, None, None, &[]);
        }
        // A search is quicker whole than in pieces one after the other.
        let chunks = chunks.min(rayon::current_num_threads() as i32);
        let chunks = (chunks / (base.via.len().min(kante_raptor::MAX_VIA) as i32 + 1)).max(1);
        let step = total / chunks;
        let all: Vec<Journey> = (0..chunks)
            .into_par_iter()
            .flat_map_iter(|k| {
                let start = from + k * step + (k > 0) as i32;
                let end = if k + 1 == chunks { from + total } else { from + (k + 1) * step };
                self.router.plan_forward(&Query { from: start, window: end - start, ..*base }, None, None, &[])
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
            None => (d * 1.35 * self.guess / profile.speed_mps).ceil() as Secs,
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
        if !nothing(&first) || req.choose.as_ref().is_some_and(|c| c.strict_walk) {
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
        let (profile, reach) = (WalkProfile { at: Some(at.walk_time()), ..profile_from(&opt) }, longest_walk(&opt));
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
        if *days.end() - *days.start() <= 3 && !stops.is_empty() {
            let mid = *days.start() + 1;
            if self.router.any_stop_active(stops, mid) {
                return true;
            }
        }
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
        opt: &wire::PlanOptions,
        max_walk: Secs,
        arrive_limit: Option<i64>,
        vias: &[ViaEnd],
    ) -> Vec<pb::Journey> {
        // Fast pre-check: collect every missing shape block and walk/detail corridor tile for `picked`
        // before burning CPU drawing walks, running leeway, and computing 3D station transfers.
        if let Some(g) = &self.ground {
            let mut missing_blocks = Vec::new();
            let cover_pair = |a: LatLon, b: LatLon| {
                let d = a.dist_m(&b);
                if d < 5000.0 {
                    let mut wbb = BBox::around(a, 110.0);
                    let wbb2 = BBox::around(b, 110.0);
                    wbb.extend(&wbb2.min);
                    wbb.extend(&wbb2.max);
                    g.covers_walk(&wbb);
                    if d < 1500.0 {
                        let mut dbb = BBox::around(a, 45.0);
                        let dbb2 = BBox::around(b, 45.0);
                        dbb.extend(&dbb2.min);
                        dbb.extend(&dbb2.max);
                        g.covers_detail(&dbb);
                    }
                }
            };
            for j in picked {
                for leg in &j.legs {
                    match *leg {
                        Leg::Access { to, .. } => {
                            cover_pair(from_end.pos, self.tt.stops[to as usize].pos);
                        }
                        Leg::Egress { from, .. } => {
                            cover_pair(self.tt.stops[from as usize].pos, to_end.pos);
                        }
                        Leg::Transfer { from, to, .. } => {
                            cover_pair(self.tt.stops[from as usize].pos, self.tt.stops[to as usize].pos);
                        }
                        Leg::Ride { trip, from_pos, to_pos, .. } => {
                            let pat = self.tt.trips[trip as usize].pattern;
                            if let Some(sh) = &self.shapes {
                                missing_blocks.clear();
                                sh.missing_blocks(pat, from_pos as usize, to_pos as usize, &mut missing_blocks);
                                for &b in &missing_blocks {
                                    g.want(format!("shapes/{b}"));
                                }
                            }
                        }
                        _ => {}
                    }
                }
            }
            if g.short() {
                return Vec::new();
            }
        }
        let memo = PlanMemo::default();
        let shape = |j: &Journey| {
            self.journey(
                j,
                lw.date,
                from_end,
                to_end,
                from_st,
                to_st,
                profile,
                lw.margin,
                opt.flatter_changes,
                max_walk,
                lw.live,
                Some(&memo),
                vias,
            )
        };
        let mut out: Vec<pb::Journey> = picked
            .par_iter()
            .map(|j| if vias.is_empty() { self.with_leeway(j, lw, shape) } else { shape(j) })
            .collect();
        if let Some(t) = arrive_limit {
            out.retain(|j| i64::from(j.arr) <= t);
        }
        keep_forward(&mut out);
        App::fold_other_ways(&mut out);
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
        let profile = WalkProfile { at: Some(asked.walk_time()), ..profile_from(opt) };
        let (margin, max_walk, live_arc) = (opt.transfer_margin_s.clamp(0, 1800), longest_walk(opt), self.live_view());
        let window = req.choose.as_ref().map_or(0, |c| c.window_s as Secs);
        let strict = req.choose.as_ref().is_some_and(|c| c.strict_walk);
        let live = live_arc.as_deref();
        let far = if strict { reach } else { far_reach(req.arrive_by, &profile, reach, max_walk) };
        let via_ep = req
            .via
            .iter()
            .map(|v| self.resolve(&v.place.clone().ok_or("via.place is required")?.into()))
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
        if via_ep.is_empty() && onboard.is_none() && self.walk.is_some() && window == 0 && reach <= 1800 {
            let from_ep = from_ep.ok_or("from is required")??;
            return self.plan_within_lazy(
                req,
                opt,
                asked,
                pg,
                wanted,
                reach,
                far,
                margin,
                max_walk,
                window,
                &profile,
                live,
                from_ep,
                to_ep,
                t0,
            );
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
        if self.short() {
            return Err(SHORT.into());
        }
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
        if self.short() {
            return Err(SHORT.into());
        }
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
                opt,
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
            Dir::ArriveBy(t) => days(t - (14 * 3600 + back + window) as i64, t - back as i64),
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
                Dir::After(t) if window > 0 => {
                    let (d, s) = time::from_unix(t);
                    (qdate, query.date) = (d, d);
                    picked = search(&query, s, window, 4);
                }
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
                    for total in [4 * 3600 + window, 14 * 3600 + window] {
                        let (d, s) = time::from_unix(t - (total + back) as i64);
                        (qdate, query.date) = (d, d);
                        let (limit, tail) = (s + total + back, if by_arrival { 0 } else { 2 * 3600 });
                        query.max_arr = by_arrival.then_some(limit);
                        picked = search(&query, s, total + tail, if tail > 0 { 6 } else { 4 })
                            .into_iter()
                            .filter(|j| {
                                if by_arrival {
                                    j.arr <= limit && (window == 0 || j.arr >= limit - window)
                                } else {
                                    j.dep <= limit
                                }
                            })
                            .collect();
                        if picked.iter().filter(|j| !is_long(j)).count() >= 3 {
                            break;
                        }
                    }
                }
            }
        }

        // A window is one result set. Rank all its departures before limiting the visible list.
        let (picked, pages) = if window > 0 {
            (picked, None)
        } else {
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
            (picked, pages)
        };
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
            opt,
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
                let mut own = self.journey(
                    &j,
                    qdate,
                    &from_end,
                    &to_end,
                    from_ep.station,
                    to_ep.station,
                    &profile,
                    margin,
                    opt.flatter_changes,
                    max_walk,
                    live,
                    None,
                    &via_ends,
                );
                self.add_leeway(&j, &mut own, &lw);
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

    #[allow(clippy::too_many_arguments)]
    fn plan_within_lazy(
        &self,
        req: &pb::PlanRequest,
        opt: &wire::PlanOptions,
        asked: Moment,
        pg: Option<Page>,
        wanted: Option<&Wanted>,
        reach: Secs,
        far: Secs,
        margin: Secs,
        max_walk: Secs,
        window: Secs,
        profile: &WalkProfile,
        live: Option<&dyn LiveView>,
        from_ep: Endpoint,
        to_ep: Endpoint,
        t0: Instant,
    ) -> Result<pb::PlanResponse, String> {
        const WANT: usize = 6;
        let (mut to_lazy, mut from_lazy) = rayon::join(
            || LazyReach::new(self, &to_ep, profile, reach, far, true),
            || LazyReach::new(self, &from_ep, profile, reach, far, false),
        );
        if self.short() {
            return Err(SHORT.into());
        }
        let from_end =
            WalkEnd { name: from_ep.place.name.clone(), pos: from_ep.pos, stop: None, end: from_lazy.end.clone() };
        let to_end = WalkEnd { name: to_ep.place.name.clone(), pos: to_ep.pos, stop: None, end: to_lazy.end.clone() };
        if to_lazy.near_stops().is_empty() && to_lazy.far_candidates().is_empty() {
            return Err(NO_STOP.into());
        }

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
        let plain_day = asked.service_time().0;
        let days = plain_day - 1..=plain_day + 2;
        let fp = self.footpaths_for(profile);
        let speed = profile.speed_mps;
        let q_max_walk = max_walk.min(1500);
        let mut query = Query {
            date: 0,
            from: 0,
            window: 0,
            max_arr: None,
            access: &[],
            access_late: &[],
            egress: &[],
            onboard: None,
            footpaths: fp,
            walk_speed: speed,
            transfer_margin: margin,
            max_walk: q_max_walk,
            max_transfers: opt.max_transfers.unwrap_or(u8::MAX).min(kante_raptor::MAX_RIDES as u8 - 1),
            modes: opt.modes,
            live,
            via: &[],
            rides: None,
            known: &[],
            eve: None,
        };

        let acc_stop = |j: &Journey| match j.legs.first() {
            Some(Leg::Access { to, .. }) => Some(*to),
            _ => None,
        };
        let egr_stop = |j: &Journey| match j.legs.last() {
            Some(Leg::Egress { from, .. }) => Some(*from),
            _ => None,
        };
        let verify_batch = |from_lazy: &mut LazyReach,
                            to_lazy: &mut LazyReach,
                            accs: &[StopIdx],
                            egrs: &[StopIdx],
                            max_s: Secs,
                            iter: &mut usize|
         -> Result<bool, String> {
            *iter += 1;
            let settle_from = !accs.is_empty() && (*iter >= 16 || (*iter >= 4 && !from_lazy.has_verified_reachable(max_s)));
            let settle_to = !egrs.is_empty() && (*iter >= 16 || (*iter >= 4 && !to_lazy.has_verified_reachable(max_s)));
            if settle_from || settle_to {
                let c1 = if settle_from {
                    from_lazy.settle_all(max_s)
                } else if !accs.is_empty() {
                    let mut acc_all = Vec::with_capacity(accs.len() * 4);
                    for &s in accs {
                        from_lazy.unverified_cluster_around(s, max_s, 180.0, &mut acc_all);
                    }
                    from_lazy.prefetch_walk_corridors(&acc_all, max_s);
                    !self.short() && from_lazy.verify_many(&acc_all, max_s)
                } else {
                    false
                };
                let c2 = if self.short() {
                    false
                } else if settle_to {
                    to_lazy.settle_all(max_s)
                } else if !egrs.is_empty() {
                    let mut egr_all = Vec::with_capacity(egrs.len() * 4);
                    for &s in egrs {
                        to_lazy.unverified_cluster_around(s, max_s, 180.0, &mut egr_all);
                    }
                    to_lazy.prefetch_walk_corridors(&egr_all, max_s);
                    !self.short() && to_lazy.verify_many(&egr_all, max_s)
                } else {
                    false
                };
                if self.short() {
                    from_lazy.commit();
                    to_lazy.commit();
                    return Err(SHORT.into());
                }
                return Ok(c1 || c2);
            }
            let mut acc_all = Vec::with_capacity(accs.len() * 4);
            for &s in accs {
                from_lazy.unverified_cluster_around(s, max_s, 180.0, &mut acc_all);
            }
            let mut egr_all = Vec::with_capacity(egrs.len() * 4);
            for &s in egrs {
                to_lazy.unverified_cluster_around(s, max_s, 180.0, &mut egr_all);
            }
            from_lazy.prefetch_walk_corridors(&acc_all, max_s);
            to_lazy.prefetch_walk_corridors(&egr_all, max_s);
            if self.short() {
                from_lazy.commit();
                to_lazy.commit();
                return Err(SHORT.into());
            }
            let c1 = from_lazy.verify_many(&acc_all, max_s);
            let c2 = to_lazy.verify_many(&egr_all, max_s);
            if self.short() {
                from_lazy.commit();
                to_lazy.commit();
                return Err(SHORT.into());
            }
            Ok(c1 || c2)
        };

        let collect_top_unverified = |cand: &[Journey],
                                      from_lazy: &LazyReach,
                                      to_lazy: &LazyReach,
                                      max_s: Secs,
                                      want: usize,
                                      backwards: bool,
                                      dep_limit: Option<Secs>|
         -> (Vec<StopIdx>, Vec<StopIdx>) {
            if cand.is_empty() || want == 0 {
                return (Vec::new(), Vec::new());
            }
            let mut need_acc = Vec::new();
            let mut need_egr = Vec::new();
            if backwards {
                // Keep last `want` with `dep <= limit` plus any `dep > limit` whose unverified access
                // could move <= limit or whose unverified egress could falsely dominate.
                let lim = dep_limit.unwrap_or(Secs::MAX);
                let in_lim: Vec<usize> = cand.iter().enumerate().filter(|(_, j)| j.dep <= lim).map(|(i, _)| i).collect();
                let start_i = in_lim.len().saturating_sub(want);
                let top_min_arr_max = in_lim[start_i..].iter().map(|&i| cand[i].arr).max().unwrap_or(Secs::MAX);
                for &i in &in_lim[start_i..] {
                    let j = &cand[i];
                    if let Some(x) = acc_stop(j).filter(|&x| !from_lazy.is_verified(x, max_s)) {
                        need_acc.push(x);
                    }
                    if let Some(x) = egr_stop(j).filter(|&x| !to_lazy.is_verified(x, max_s)) {
                        need_egr.push(x);
                    }
                }
                for j in cand.iter().filter(|j| j.dep > lim) {
                    let sa = acc_stop(j).filter(|&x| !from_lazy.is_verified(x, max_s));
                    let se = egr_stop(j).filter(|&x| !to_lazy.is_verified(x, max_s));
                    if sa.is_some_and(|x| j.dep - (max_s - from_lazy.lb_of(x)).max(0) <= lim)
                        || (se.is_some() && j.arr <= top_min_arr_max)
                    {
                        if let Some(x) = sa {
                            need_acc.push(x);
                        }
                        if let Some(x) = se {
                            need_egr.push(x);
                        }
                    }
                }
            } else {
                let dep_cut = if cand.len() >= want { cand[want - 1].dep } else { Secs::MAX };
                for (idx, j) in cand.iter().enumerate() {
                    let sa = acc_stop(j).filter(|&x| !from_lazy.is_verified(x, max_s));
                    let se = egr_stop(j).filter(|&x| !to_lazy.is_verified(x, max_s));
                    if idx < want || sa.is_some_and(|x| j.dep - (max_s - from_lazy.lb_of(x)).max(0) <= dep_cut) {
                        if let Some(x) = sa {
                            need_acc.push(x);
                        }
                        if let Some(x) = se {
                            need_egr.push(x);
                        }
                    }
                }
            }
            need_acc.sort_unstable();
            need_acc.dedup();
            need_egr.sort_unstable();
            need_egr.dedup();
            (need_acc, need_egr)
        };

        // Run a lazy `wide` search for `long` journeys ONLY (never re-scanning `near -> near`!),
        // using exact piecewise `U(t)` upper bounds derived from already-verified `near_ref`.
        let run_wide_lazy = |from_lazy: &mut LazyReach,
                             to_lazy: &mut LazyReach,
                             q: &Query,
                             w_from: Secs,
                             w_total: Secs,
                             _chunks: i32,
                             near_ref: &[Journey],
                             backwards: bool,
                             dep_limit: Option<Secs>,
                             all_in_window: bool|
         -> Result<Vec<Journey>, String> {
            let mut long_out: Vec<Journey> = Vec::new();
            // Build exact elementary `(a, b, max_dur, cap_arr)` intervals when `!all_in_window && !backwards && near_ref.len() >= WANT`.
            let intervals: Vec<(Secs, Secs, Secs, Option<Secs>)> =
                if !all_in_window && !backwards && near_ref.len() >= WANT {
                    far_intervals(near_ref, w_from, WANT, q.max_arr)
                } else {
                    vec![(w_from, w_from + w_total, q.max_arr.map_or(Secs::MAX, |m| m - w_from), q.max_arr)]
                };
            if intervals.is_empty() {
                return Ok(Vec::new());
            }
            if near_ref.is_empty() {
                from_lazy.settle_all(far);
                to_lazy.settle_all(far);
                if self.short() {
                    from_lazy.commit();
                    to_lazy.commit();
                    return Err(SHORT.into());
                }
            }
            let mut wide_iter = 0usize;
            loop {
                let near_acc = from_lazy.near_stops();
                let near_egr = to_lazy.near_stops();
                let far_acc: Vec<(StopIdx, Secs)> = from_lazy.far_candidates();
                let far_egr: Vec<(StopIdx, Secs)> = to_lazy.far_candidates();
                if far_acc.is_empty() && far_egr.is_empty() {
                    long_out.clear();
                    break;
                }
                let far_acc_set: FxHashSet<StopIdx> = far_acc.iter().map(|&(s, _)| s).collect();
                let far_egr_set: FxHashSet<StopIdx> = far_egr.iter().map(|&(s, _)| s).collect();
                let egr_all: Vec<(StopIdx, Secs)> = near_egr.iter().chain(&far_egr).copied().collect();
                let acc_slack = from_lazy.max_unverified_slack(far);
                let near_acc_slack = from_lazy.max_unverified_slack(reach);
                // Exact live-aware interval feasibility check (1 static backward Dijkstra + per-interval live overlay!).
                let (q1_iv_idx, fa_mask) = if !far_acc.is_empty() && !egr_all.is_empty() {
                    self.router
                        .filter_intervals(fp, &egr_all, speed, q_max_walk, live, q.date, &far_acc, &intervals)
                } else {
                    (Vec::new(), Vec::new())
                };
                let fa_kept: Vec<(StopIdx, Secs)> =
                    far_acc.iter().zip(&fa_mask).filter_map(|(&c, &ok)| ok.then_some(c)).collect();
                let (q2_iv_idx, _) = if !far_egr.is_empty() && !near_acc.is_empty() {
                    self.router
                        .filter_intervals(fp, &far_egr, speed, q_max_walk, live, q.date, &near_acc, &intervals)
                } else {
                    (Vec::new(), Vec::new())
                };
                let mut long = Vec::new();
                let build_ivs = |idxs: &[usize], slack: Secs| -> Vec<(Secs, Secs, Option<Secs>)> {
                    let mut out: Vec<(Secs, Secs, Option<Secs>)> = Vec::with_capacity(idxs.len());
                    for &i in idxs {
                        let (ia, ib, _, cap) = intervals[i];
                        let w = (ib - ia + slack).min(w_from + w_total - ia).max(0);
                        if let Some(last) = out.last_mut() {
                            if last.2 == cap && ia <= last.0.saturating_add(last.1).saturating_add(1) {
                                let new_end = (ia.saturating_add(w)).max(last.0.saturating_add(last.1));
                                last.1 = new_end - last.0;
                                continue;
                            }
                        }
                        out.push((ia, w, cap));
                    }
                    out
                };
                // Sub-query 1: `far_acc -> (near_egr + far_egr)` across surviving intervals (1 shared TargetBounds!).
                let single_want = (near_ref.is_empty() && !all_in_window && !backwards).then_some((WANT, acc_slack));
                if !fa_kept.is_empty() && !q1_iv_idx.is_empty() {
                    let q1_ivs = build_ivs(&q1_iv_idx, acc_slack);
                    let q1 = Query {
                        from: q1_ivs[0].0,
                        window: q1_ivs[0].1,
                        max_arr: q1_ivs[0].2,
                        access: &fa_kept,
                        access_late: &[],
                        egress: &egr_all,
                        ..*q
                    };
                    if q1_ivs.len() == 1 && single_want.is_some() {
                        long.extend(self.router.plan_forward(&q1, single_want, None, &[]));
                    } else {
                        long.extend(self.router.plan_forward_intervals(&q1, &q1_ivs));
                    }
                }
                // Sub-query 2: `near_acc -> far_egr` across surviving intervals (1 shared TargetBounds!).
                let single_want2 = (near_ref.is_empty() && !all_in_window && !backwards).then_some((WANT, near_acc_slack));
                if !q2_iv_idx.is_empty() {
                    let q2_ivs = build_ivs(&q2_iv_idx, near_acc_slack);
                    let q2 = Query {
                        from: q2_ivs[0].0,
                        window: q2_ivs[0].1,
                        max_arr: q2_ivs[0].2,
                        access: &near_acc,
                        access_late: &[],
                        egress: &far_egr,
                        ..*q
                    };
                    if q2_ivs.len() == 1 && single_want2.is_some() {
                        long.extend(self.router.plan_forward(&q2, single_want2, None, &[]));
                    } else {
                        long.extend(self.router.plan_forward_intervals(&q2, &q2_ivs));
                    }
                }
                if !long.is_empty() {
                    long = pareto_merge(long);
                }
                if let Some(lim) = dep_limit {
                    long.retain(|j| j.dep <= lim);
                }
                // Filter against already-verified `near_ref` using exact `with_long_walks` criterion
                // (plus the double-handicap check matching `long_walk_search` when BOTH ends are far).
                long.retain(|j| {
                    let both_far = acc_stop(j).is_some_and(|s| far_acc_set.contains(&s))
                        && egr_stop(j).is_some_and(|s| far_egr_set.contains(&s));
                    !near_ref.iter().any(|k| {
                        let killed_by_worth = j.dep - k.dep < LONG_WALK_SAVES
                            && (j.dep - k.dep).max(0) + (k.arr - j.arr) < LONG_WALK_SAVES;
                        let killed_by_double = both_far
                            && k.dep >= j.dep - LONG_WALK_SAVES
                            && k.arr <= j.arr + LONG_WALK_SAVES
                            && k.transfers <= j.transfers;
                        killed_by_worth || killed_by_double
                    })
                });
                if !all_in_window && !near_ref.is_empty() {
                    if backwards {
                        if let Some(first) = near_ref.first() {
                            long.retain(|j| j.dep >= first.dep);
                        }
                    } else if near_ref.len() >= WANT {
                        let cut = near_ref[WANT - 1].dep;
                        long.retain(|j| {
                            let slack = acc_stop(j)
                                .filter(|&x| !from_lazy.is_verified(x, far))
                                .map_or(0, |x| (far - from_lazy.lb_of(x)).max(0));
                            j.dep - slack <= cut
                        });
                    }
                }
                let (mut need_acc, mut need_egr) = (Vec::new(), Vec::new());
                let verify_slice: &[Journey] = if all_in_window {
                    &long
                } else if backwards {
                    &long[long.len().saturating_sub(WANT)..]
                } else {
                    &long[..long.len().min(WANT)]
                };
                for j in verify_slice {
                    if let Some(x) = acc_stop(j) {
                        let ms = if far_acc_set.contains(&x) { far } else { reach };
                        if !from_lazy.is_verified(x, ms) {
                            need_acc.push((x, ms));
                        }
                    }
                    if let Some(x) = egr_stop(j) {
                        let ms = if far_egr_set.contains(&x) { far } else { reach };
                        if !to_lazy.is_verified(x, ms) {
                            need_egr.push((x, ms));
                        }
                    }
                }
                // Also verify any unverified stop in `long[WANT..]` that could jump into `WANT`
                if !all_in_window && !backwards && long.len() > WANT {
                    let dep_cut = long[WANT - 1].dep;
                    for j in &long[WANT..] {
                        if let Some(x) = acc_stop(j) {
                            let ms = if far_acc_set.contains(&x) { far } else { reach };
                            if !from_lazy.is_verified(x, ms) && j.dep - (ms - from_lazy.lb_of(x)).max(0) <= dep_cut {
                                need_acc.push((x, ms));
                                if let Some(y) = egr_stop(j) {
                                    let ems = if far_egr_set.contains(&y) { far } else { reach };
                                    if !to_lazy.is_verified(y, ems) {
                                        need_egr.push((y, ems));
                                    }
                                }
                            }
                        }
                    }
                }
                if need_acc.is_empty() && need_egr.is_empty() {
                    long_out = long;
                    break;
                }
                let mut changed = false;
                let (mut na_near, mut na_far) = (Vec::new(), Vec::new());
                for (s, ms) in need_acc {
                    if ms == reach {
                        na_near.push(s);
                    } else {
                        na_far.push(s);
                    }
                }
                let (mut ne_near, mut ne_far) = (Vec::new(), Vec::new());
                for (s, ms) in need_egr {
                    if ms == reach {
                        ne_near.push(s);
                    } else {
                        ne_far.push(s);
                    }
                }
                wide_iter += 1;
                if wide_iter >= 16 {
                    if !na_near.is_empty() {
                        changed |= from_lazy.settle_all(reach);
                    }
                    if !na_far.is_empty() {
                        changed |= from_lazy.settle_all(far);
                    }
                    if !ne_near.is_empty() {
                        changed |= to_lazy.settle_all(reach);
                    }
                    if !ne_far.is_empty() {
                        changed |= to_lazy.settle_all(far);
                    }
                } else {
                    if !na_near.is_empty() {
                        changed |= if wide_iter >= 4 && !from_lazy.has_verified_reachable(reach) {
                            from_lazy.settle_all(reach)
                        } else {
                            from_lazy.verify_many(&na_near, reach)
                        };
                    }
                    if !na_far.is_empty() {
                        changed |= if wide_iter >= 4 && !from_lazy.has_verified_reachable(far) {
                            from_lazy.settle_all(far)
                        } else {
                            from_lazy.verify_many(&na_far, far)
                        };
                    }
                    if !ne_near.is_empty() {
                        changed |= if wide_iter >= 4 && !to_lazy.has_verified_reachable(reach) {
                            to_lazy.settle_all(reach)
                        } else {
                            to_lazy.verify_many(&ne_near, reach)
                        };
                    }
                    if !ne_far.is_empty() {
                        changed |= if wide_iter >= 4 && !to_lazy.has_verified_reachable(far) {
                            to_lazy.settle_all(far)
                        } else {
                            to_lazy.verify_many(&ne_far, far)
                        };
                    }
                }
                if self.short() {
                    from_lazy.commit();
                    to_lazy.commit();
                    return Err(SHORT.into());
                }
                if !changed {
                    long_out = long;
                    break;
                }
            }
            Ok(long_out)
        };

        let near_served = self.served(&from_lazy.near_stops(), &days) && self.served(&to_lazy.near_stops(), &days);
        let far_possible = far > reach
            && ((self.served(&to_lazy.far_candidates(), &days)
                && (self.served(&from_lazy.near_stops(), &days) || self.served(&from_lazy.far_candidates(), &days)))
                || (self.served(&from_lazy.far_candidates(), &days) && self.served(&to_lazy.near_stops(), &days)));

        let (mut near_res, mut long_res, mut qdate): (Vec<Journey>, Vec<Journey>, Date) = (Vec::new(), Vec::new(), 0);
        if near_served || far_possible {
            match dir {
                Dir::After(t) if window > 0 => {
                    let (d, s) = time::from_unix(t);
                    (qdate, query.date) = (d, d);
                    if near_served {
                        let mut iter_w = 0usize;
                        loop {
                            let acc = from_lazy.near_stops();
                            let egr = to_lazy.near_stops();
                            if acc.is_empty() || egr.is_empty() {
                                near_res.clear();
                                break;
                            }
                            let cand = self.range(&Query { access: &acc, egress: &egr, ..query }, s, window, 4);
                            let mut need_acc = Vec::new();
                            let mut need_egr = Vec::new();
                            for j in &cand {
                                if let Some(x) = acc_stop(j).filter(|&x| !from_lazy.is_verified(x, reach)) {
                                    need_acc.push(x);
                                }
                                if let Some(x) = egr_stop(j).filter(|&x| !to_lazy.is_verified(x, reach)) {
                                    need_egr.push(x);
                                }
                            }
                            // Probe unverified access stops only on `[s + window + 1, s + window + max_slack]`
                            // so verified journeys past `s + window` cannot dominate unverified ones inside the window.
                            let max_slack = from_lazy.max_unverified_slack(reach);
                            if max_slack > 0 {
                                let unv_acc = from_lazy.unverified_near_stops();
                                if !unv_acc.is_empty() {
                                    let probe = self.range(
                                        &Query { access: &unv_acc, egress: &egr, ..query },
                                        s + window + 1,
                                        max_slack.saturating_sub(1),
                                        2,
                                    );
                                    for j in &probe {
                                        if let Some(x) = acc_stop(j) {
                                            if j.dep - (reach - from_lazy.lb_of(x)).max(0) <= s + window {
                                                need_acc.push(x);
                                                if let Some(y) = egr_stop(j).filter(|&y| !to_lazy.is_verified(y, reach))
                                                {
                                                    need_egr.push(y);
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                            need_acc.sort_unstable();
                            need_acc.dedup();
                            need_egr.sort_unstable();
                            need_egr.dedup();
                            if need_acc.is_empty() && need_egr.is_empty() {
                                near_res = cand;
                                break;
                            }
                            let changed =
                                verify_batch(&mut from_lazy, &mut to_lazy, &need_acc, &need_egr, reach, &mut iter_w)?;
                            if !changed {
                                near_res = cand;
                                break;
                            }
                        }
                    }
                    if far_possible {
                        long_res = run_wide_lazy(
                            &mut from_lazy,
                            &mut to_lazy,
                            &query,
                            s,
                            window,
                            4,
                            &near_res,
                            false,
                            None,
                            true,
                        )?;
                    }
                }
                Dir::After(t) => {
                    let (d, s) = time::from_unix(t);
                    (qdate, query.date) = (d, d);
                    let mut used_extended = false;
                    if near_served {
                        let safe_cut = s + 4 * 3600 - 1800;
                        let mut iter = 0usize;
                        loop {
                            let acc = from_lazy.near_stops();
                            let egr = to_lazy.near_stops();
                            if acc.is_empty() || egr.is_empty() {
                                near_res.clear();
                                break;
                            }
                            let max_slack = from_lazy.max_unverified_slack(reach);
                            let acc_slacks = from_lazy.access_slacks(&acc, reach);
                            let full_4h_w = (4 * 3600).max(4 * 3600 - 1800 + max_slack);
                            let cand = self.router.plan_forward(
                                &Query { from: s, window: full_4h_w, access: &acc, egress: &egr, ..query },
                                Some((WANT, max_slack)),
                                Some((safe_cut, 3)),
                                &acc_slacks,
                            );
                            let want_check = if iter == 0 { WANT + 2 } else { cand.len() };
                            let (need_acc, need_egr) =
                                collect_top_unverified(&cand, &from_lazy, &to_lazy, reach, want_check, false, None);
                            if !need_acc.is_empty() || !need_egr.is_empty() {
                                let changed =
                                    verify_batch(&mut from_lazy, &mut to_lazy, &need_acc, &need_egr, reach, &mut iter)?;
                                if changed {
                                    continue;
                                }
                            }
                            near_res = cand;
                            break;
                        }
                        let safe_near = near_res.iter().filter(|j| j.dep <= safe_cut).count();
                        if safe_near >= 3 {
                            near_res.retain(|j| j.dep <= safe_cut);
                        } else {
                            used_extended = true;
                            let mut iter_ext = 0usize;
                            loop {
                                let acc = from_lazy.near_stops();
                                let egr = to_lazy.near_stops();
                                if acc.is_empty() || egr.is_empty() {
                                    near_res.clear();
                                    break;
                                }
                                let max_slack = from_lazy.max_unverified_slack(reach);
                                let acc_slacks = from_lazy.access_slacks(&acc, reach);
                                near_res = self.router.plan_forward(
                                    &Query { from: s, window: 16 * 3600, access: &acc, egress: &egr, ..query },
                                    Some((WANT, max_slack)),
                                    None,
                                    &acc_slacks,
                                );
                                let (need_acc, need_egr) =
                                    collect_top_unverified(&near_res, &from_lazy, &to_lazy, reach, WANT, false, None);
                                if !need_acc.is_empty() || !need_egr.is_empty() {
                                    let changed = verify_batch(
                                        &mut from_lazy,
                                        &mut to_lazy,
                                        &need_acc,
                                        &need_egr,
                                        reach,
                                        &mut iter_ext,
                                    )?;
                                    if changed {
                                        continue;
                                    }
                                }
                                break;
                            }
                        }
                    } else {
                        used_extended = true;
                    }

                    // Exact piecewise `U(t)` `far` pruning + optional lazy `wide` search (1-shot `bounds_to` inside `run_wide_lazy`).
                    if far_possible {
                        let (wide_total, wide_chunks) = if !used_extended && near_res.len() >= WANT {
                            let slack = from_lazy.max_unverified_slack(far);
                            ((near_res[WANT - 1].dep - s + slack).clamp(600, 4 * 3600), 4)
                        } else if !used_extended {
                            (4 * 3600, 4)
                        } else {
                            (16 * 3600, 4)
                        };
                        long_res = run_wide_lazy(
                            &mut from_lazy,
                            &mut to_lazy,
                            &query,
                            s,
                            wide_total,
                            wide_chunks,
                            &near_res,
                            false,
                            (!used_extended).then_some(s + 4 * 3600 - 1800),
                            false,
                        )?;
                    }

                    // +16h and +32h fallback if both near and long are still empty
                    for hours in [16, 32] {
                        if !near_res.is_empty() || !long_res.is_empty() {
                            break;
                        }
                        let (d2, s2) = time::from_unix(t + hours * 3600);
                        (qdate, query.date) = (d2, d2);
                        if near_served {
                            let mut iter_f = 0usize;
                            loop {
                                let acc = from_lazy.near_stops();
                                let egr = to_lazy.near_stops();
                                if acc.is_empty() || egr.is_empty() {
                                    near_res.clear();
                                    break;
                                }
                                let cand =
                                    self.range(&Query { access: &acc, egress: &egr, ..query }, s2 + 1, 16 * 3600, 4);
                                let (need_acc, need_egr) =
                                    collect_top_unverified(&cand, &from_lazy, &to_lazy, reach, WANT, false, None);
                                if need_acc.is_empty() && need_egr.is_empty() {
                                    near_res = cand;
                                    break;
                                }
                                if !verify_batch(&mut from_lazy, &mut to_lazy, &need_acc, &need_egr, reach, &mut iter_f)?
                                {
                                    near_res = cand;
                                    break;
                                }
                            }
                        }
                        if far_possible {
                            long_res = run_wide_lazy(
                                &mut from_lazy,
                                &mut to_lazy,
                                &query,
                                s2 + 1,
                                16 * 3600,
                                4,
                                &near_res,
                                false,
                                None,
                                false,
                            )?;
                        }
                    }
                }
                Dir::ArriveBy(t) => {
                    // `far == reach` for arrive_by, so `wide` is never needed.
                    // Progressive backward window when `window == 0`: earlier departures can NEVER dominate later ones!
                    let acc0 = from_lazy.near_stops();
                    let egr0 = to_lazy.near_stops();
                    let l_min_raw = self.router.min_transit_secs(fp, &acc0, &egr0, speed, q_max_walk, live, None);
                    let l_min = if l_min_raw == Secs::MAX { 0 } else { l_min_raw };
                    let totals: Vec<Secs> = if window == 0 && l_min > 0 {
                        let w0 = (l_min + if l_min <= 1800 { 2400 } else { 4200 }).min(4 * 3600);
                        if w0 < 4 * 3600 {
                            vec![w0, 4 * 3600, 14 * 3600]
                        } else {
                            vec![4 * 3600, 14 * 3600]
                        }
                    } else {
                        vec![4 * 3600 + window, 14 * 3600 + window]
                    };
                    for total in totals {
                        let (d, s) = time::from_unix(t - total as i64);
                        (qdate, query.date) = (d, d);
                        let limit = s + total;
                        query.max_arr = Some(limit);
                        let mut cand: Vec<Journey> = Vec::new();
                        let mut iter_ab = 0usize;
                        loop {
                            let acc = from_lazy.near_stops();
                            let egr = to_lazy.near_stops();
                            if acc.is_empty() || egr.is_empty() {
                                cand.clear();
                                break;
                            }
                            let chunks = if total <= 3600 { 2 } else { 4 };
                            let raw = self.range(&Query { access: &acc, egress: &egr, ..query }, s, total, chunks);
                            if window > 0 {
                                // Verify any journey whose arrival could land inside `[limit - window, limit]`.
                                let mut need_acc = Vec::new();
                                let mut need_egr = Vec::new();
                                for j in &raw {
                                    let se = egr_stop(j).filter(|&x| !to_lazy.is_verified(x, reach));
                                    let max_arr_j = j.arr + se.map_or(0, |x| (reach - to_lazy.lb_of(x)).max(0));
                                    if j.arr <= limit && max_arr_j >= limit - window {
                                        if let Some(x) = acc_stop(j).filter(|&x| !from_lazy.is_verified(x, reach)) {
                                            need_acc.push(x);
                                        }
                                        if let Some(x) = se {
                                            need_egr.push(x);
                                        }
                                    }
                                }
                                need_acc.sort_unstable();
                                need_acc.dedup();
                                need_egr.sort_unstable();
                                need_egr.dedup();
                                if need_acc.is_empty() && need_egr.is_empty() {
                                    cand = raw
                                        .into_iter()
                                        .filter(|j| j.arr <= limit && j.arr >= limit - window)
                                        .collect();
                                    break;
                                }
                                if !verify_batch(&mut from_lazy, &mut to_lazy, &need_acc, &need_egr, reach, &mut iter_ab)? {
                                    cand = raw
                                        .into_iter()
                                        .filter(|j| j.arr <= limit && j.arr >= limit - window)
                                        .collect();
                                    break;
                                }
                            } else {
                                let in_arr: Vec<Journey> = raw.into_iter().filter(|j| j.arr <= limit).collect();
                                let (need_acc, need_egr) = collect_top_unverified(
                                    &in_arr,
                                    &from_lazy,
                                    &to_lazy,
                                    reach,
                                    WANT,
                                    true,
                                    None,
                                );
                                if need_acc.is_empty() && need_egr.is_empty() {
                                    cand = in_arr;
                                    break;
                                }
                                if !verify_batch(&mut from_lazy, &mut to_lazy, &need_acc, &need_egr, reach, &mut iter_ab)? {
                                    cand = in_arr;
                                    break;
                                }
                            }
                        }
                        near_res = cand;
                        let enough = if window == 0 && total < 4 * 3600 { WANT } else { 3 };
                        if near_res.len() >= enough {
                            break;
                        }
                    }
                }
                Dir::Before(t) => {
                    for total in [4 * 3600 + window, 14 * 3600 + window] {
                        let (d, s) = time::from_unix(t - total as i64);
                        (qdate, query.date) = (d, d);
                        let (limit, tail) = (s + total, 2 * 3600);
                        query.max_arr = None;
                        if near_served {
                            let mut iter_bf = 0usize;
                            loop {
                                let acc = from_lazy.near_stops();
                                let egr = to_lazy.near_stops();
                                if acc.is_empty() || egr.is_empty() {
                                    near_res.clear();
                                    break;
                                }
                                let raw = self.range(
                                    &Query { access: &acc, egress: &egr, ..query },
                                    s,
                                    total + tail,
                                    6,
                                );
                                let (need_acc, need_egr) = if window > 0 {
                                    let (mut na, mut ne) = (Vec::new(), Vec::new());
                                    for j in &raw {
                                        let sa = acc_stop(j).filter(|&x| !from_lazy.is_verified(x, reach));
                                        let se = egr_stop(j).filter(|&x| !to_lazy.is_verified(x, reach));
                                        if j.dep <= limit
                                            || sa.is_some_and(|x| j.dep - (reach - from_lazy.lb_of(x)).max(0) <= limit)
                                            || se.is_some()
                                        {
                                            if let Some(x) = sa {
                                                na.push(x);
                                            }
                                            if let Some(x) = se {
                                                ne.push(x);
                                            }
                                        }
                                    }
                                    na.sort_unstable();
                                    na.dedup();
                                    ne.sort_unstable();
                                    ne.dedup();
                                    (na, ne)
                                } else {
                                    collect_top_unverified(
                                        &raw,
                                        &from_lazy,
                                        &to_lazy,
                                        reach,
                                        WANT,
                                        true,
                                        Some(limit),
                                    )
                                };
                                if need_acc.is_empty() && need_egr.is_empty() {
                                    near_res = raw.into_iter().filter(|j| j.dep <= limit).collect();
                                    break;
                                }
                                if !verify_batch(&mut from_lazy, &mut to_lazy, &need_acc, &need_egr, reach, &mut iter_bf)? {
                                    near_res = raw.into_iter().filter(|j| j.dep <= limit).collect();
                                    break;
                                }
                            }
                        }
                        if far_possible {
                            long_res = run_wide_lazy(
                                &mut from_lazy,
                                &mut to_lazy,
                                &query,
                                s,
                                total + tail,
                                6,
                                &near_res,
                                true,
                                Some(limit),
                                window > 0,
                            )?;
                        }
                        if near_res.len() >= 3 {
                            break;
                        }
                    }
                }
            }
        }

        // Rank / cut / page exactly like `plan_within`
        let (picked, pages) = if window > 0 {
            let all = with_long_walks(near_res, long_res);
            (all, None)
        } else {
            let backwards = matches!(dir, Dir::Before(_) | Dir::ArriveBy(_));
            let cut = |js: &mut Vec<Journey>| {
                if backwards {
                    drop(js.drain(..js.len().saturating_sub(WANT)));
                } else {
                    js.truncate(WANT);
                }
            };
            cut(&mut near_res);
            match (backwards, near_res.first(), near_res.last()) {
                (false, _, Some(last)) => long_res.retain(|j| j.dep <= last.dep),
                (true, Some(first), _) => long_res.retain(|j| j.dep >= first.dep),
                _ => {}
            }
            cut(&mut long_res);
            let rescue = !matches!(dir, Dir::ArriveBy(_));
            let ((mut picked, near_pages), (long, long_pages)) = (page(near_res, rescue), page(long_res, rescue));
            let pages = near_pages.or(long_pages);
            picked.extend(long);
            picked.sort_by_key(|j| (j.dep, j.arr, j.transfers));
            (picked, pages)
        };

        // Commit pre-leeway reach BEFORE `preverify_for_leeway` / `finish_journeys` so any retry round
        // loads the exact same `near_stops()` and hits `router.memo` in 0 ms!
        from_lazy.commit();
        to_lazy.commit();

        // Pre-verify any unverified stops that could enter `other_ways` (and `wanted` rides) so leeway is 100% exact.
        self.preverify_for_leeway(&picked, qdate, fp, speed, margin, query.modes, live, reach, &mut from_lazy, &mut to_lazy)?;
        if let Some(rides) = wanted.filter(|_| pg.is_none()).and_then(|w| w.rides.as_ref()) {
            if let (Some(first), Some(last)) = (rides.first(), rides.last()) {
                let s0 = self.trip_stops(first.trip)[first.from as usize];
                let s1 = self.trip_stops(last.trip)[last.to as usize];
                from_lazy.verify(s0, far);
                to_lazy.verify(s1, far);
                if self.short() {
                    return Err(SHORT.into());
                }
            }
        }

        let verified_access = from_lazy.verified_near_stops();
        let verified_egress = to_lazy.verified_near_stops();
        let refs: Vec<&Journey> = picked.iter().collect();
        let lw = Leeway {
            date: qdate,
            footpaths: fp,
            speed,
            margin,
            modes: query.modes,
            live,
            access: &verified_access,
            egress: &verified_egress,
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
            profile,
            opt,
            max_walk,
            arrive_limit,
            &[],
        );
        if !self.short() {
            from_lazy.commit();
            to_lazy.commit();
        }
        let start = match dir {
            Dir::After(t) => t,
            Dir::Before(t) | Dir::ArriveBy(t) => journeys.last().map_or(t, |j| i64::from(j.dep)),
        };
        if let Some(rides) = wanted.filter(|_| pg.is_none()).and_then(|w| w.rides.as_ref()) {
            let verified_far_acc = from_lazy.verified_far_stops();
            let verified_far_egr = to_lazy.verified_far_stops();
            let ends = restore::Ends {
                from: (&from_end, from_ep.station),
                to: (&to_end, to_ep.station),
                access: [&verified_access, &verified_far_acc],
                egress: [&verified_egress, &verified_far_egr],
                vias: &[],
                walks: Vec::new(),
                direct: (None, None),
                profile,
            };
            if let Some(j) = self.put_together(rides, &ends, &lw) {
                let mut own = self.journey(
                    &j,
                    qdate,
                    &from_end,
                    &to_end,
                    from_ep.station,
                    to_ep.station,
                    profile,
                    margin,
                    opt.flatter_changes,
                    max_walk,
                    live,
                    None,
                    &[],
                );
                self.add_leeway(&j, &mut own, &lw);
                let of = crate::choose::rides_of(&own);
                journeys.retain(|j| crate::choose::rides_of(j) != of);
                journeys.push(own);
            }
        }
        let walk_only = pg.is_none().then(|| self.direct_walk(&from_end, &to_end, start, profile)).flatten();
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

    #[allow(clippy::too_many_arguments)]
    fn preverify_for_leeway(
        &self,
        picked: &[Journey],
        date: Date,
        footpaths: &Footpaths,
        speed: f32,
        margin: Secs,
        modes: u16,
        live: Option<&dyn LiveView>,
        reach: Secs,
        from_lazy: &mut LazyReach,
        to_lazy: &mut LazyReach,
    ) -> Result<(), String> {
        if picked.is_empty()
            || (!from_lazy.has_unverified_within(reach, reach) && !to_lazy.has_unverified_within(reach, reach))
        {
            return Ok(());
        }
        let tt = &self.tt;
        let base = time::to_unix(date, 0);
        let acc_cands = from_lazy.near_stops();
        let egr_cands = to_lazy.near_stops();
        let acc_map: FxHashMap<StopIdx, Secs> = acc_cands.iter().copied().collect();
        let egr_map: FxHashMap<StopIdx, Secs> = egr_cands.iter().copied().collect();
        let lw_dummy = Leeway { date, footpaths, speed, margin, modes, live, access: &[], egress: &[] };
        let mut need_acc: Vec<StopIdx> = Vec::new();
        let mut need_egr: Vec<StopIdx> = Vec::new();
        let mut evs = Vec::new();
        let board = self.router.for_date(date, live);
        // Build `unv_egr_pats` lazily ONLY if a multi-ride `(Some(p), true)` leg exists.
        let has_unv_egr = to_lazy.has_unverified_within(reach, reach);
        let mut unv_egr_pats_opt: Option<FxHashMap<PatternIdx, u16>> = None;
        // Precompute direct `(access -> egress)` common patterns ONCE across all journeys in `picked`,
        // filtering `acc_cands` by `max_direct_acc_lim` to avoid scanning distant stops.
        let max_direct_acc_lim: Secs = picked
            .iter()
            .filter_map(|j| {
                let n_rides = j.legs.iter().filter(|l| matches!(l, Leg::Ride { .. })).count();
                if n_rides != 1 {
                    return None;
                }
                j.legs.iter().find_map(|l| match *l {
                    Leg::Access { dep, arr, .. } => Some(((arr - dep) as i64 + NEAR_WALK_S).min(reach as i64) as Secs),
                    _ => None,
                })
            })
            .max()
            .unwrap_or(0);
        let mut direct_common: Option<Vec<(PatternIdx, u16, u16)>> = None;

        for j in picked {
            let rides: Vec<Ride> = j.legs.iter().copied().filter_map(Ride::from_leg).collect();
            if rides.is_empty() {
                continue;
            }
            let leave = j.legs.iter().find_map(|l| match *l {
                Leg::Access { dep, arr, .. } => Some((base + dep as i64, (arr - dep) as i64)),
                _ => None,
            });
            let journey_arr = base + j.arr as i64;
            for (i, &r) in rides.iter().enumerate() {
                let in_run = r.stay || rides.get(i + 1).is_some_and(|x| x.stay);
                if r.onboard || in_run {
                    continue;
                }
                let last = i + 1 == rides.len();
                let prev = i.checked_sub(1).map(|k| rides[k]);
                match (prev, last) {
                    (None, false) => {
                        let Some((dep, walked)) = leave else { continue };
                        let acc_lim = (walked + NEAR_WALK_S).min(reach as i64) as Secs;
                        if !from_lazy.has_unverified_within(acc_lim, reach) {
                            continue;
                        }
                        let nx = rides[i + 1];
                        let at = self.trip_stops(nx.trip)[nx.from];
                        let by = self.live_dep(nx.trip, nx.date, nx.from, live);
                        let mut ends: FxHashMap<StopIdx, i64> = FxHashMap::default();
                        for (s, _) in self.near(&lw_dummy, at, NEAR_WALK_S) {
                            if let Some(w) = self.walk_s(&lw_dummy, s, at).filter(|&w| w <= NEAR_WALK_S) {
                                ends.insert(s, w + margin as i64);
                                if !from_lazy.is_verified(s, reach) && acc_map.contains_key(&s) {
                                    need_acc.push(s);
                                }
                            }
                        }
                        let mut end_pats: FxHashMap<PatternIdx, u16> = FxHashMap::default();
                        for &es in ends.keys() {
                            for &(pat, pos) in tt.stop_patterns(es) {
                                if tt.lines[tt.patterns[pat as usize].line as usize].mode.bit() & modes != 0
                                    && tt.pattern_flags(pat)[pos as usize] & FLAG_NO_DROPOFF == 0
                                {
                                    let e = end_pats.entry(pat).or_insert(pos);
                                    if pos > *e {
                                        *e = pos;
                                    }
                                }
                            }
                        }
                        for (&pat, &max_ep) in &end_pats {
                            let (ps, flags) = (tt.pattern_stops(pat), tt.pattern_flags(pat));
                            for pos in 0..(max_ep as usize).min(ps.len()) {
                                if flags[pos] & FLAG_NO_PICKUP != 0 {
                                    continue;
                                }
                                let s = ps[pos];
                                if from_lazy.is_verified(s, reach) {
                                    continue;
                                }
                                let Some(&lb) = acc_map.get(&s).filter(|&&lb| lb <= acc_lim) else { continue };
                                let ok_from = dep + lb as i64;
                                if ok_from > by {
                                    continue;
                                }
                                evs.clear();
                                board.pattern_departures(
                                    pat,
                                    pos as u16,
                                    (ok_from - base) as Secs,
                                    (by - base) as Secs,
                                    &mut evs,
                                );
                                if evs.iter().any(|ev| {
                                    !ev.cancelled
                                        && !rides.iter().any(|y| y.trip == ev.trip)
                                        && self.best_alight(ev.trip, ev.date, pos + 1, &ends, by, live).is_some()
                                }) {
                                    need_acc.push(s);
                                }
                            }
                        }
                    }
                    (Some(p), true) => {
                        if !has_unv_egr {
                            continue;
                        }
                        let by = journey_arr + LAST_SLACK_S;
                        let p_stops = self.trip_stops(p.trip);
                        for k in p.to..p_stops.len() {
                            let s = p_stops[k];
                            if !to_lazy.is_verified(s, reach) {
                                if let Some(&lb) = egr_map.get(&s) {
                                    if self.live_arr(p.trip, p.date, k, live) + lb as i64 <= by {
                                        need_egr.push(s);
                                    }
                                }
                            }
                        }
                        let unv_egr_pats = unv_egr_pats_opt.get_or_insert_with(|| {
                            let mut m: FxHashMap<PatternIdx, u16> = FxHashMap::default();
                            for &(es, _) in &egr_cands {
                                if to_lazy.is_verified(es, reach) {
                                    continue;
                                }
                                for &(pat, pos) in tt.stop_patterns(es) {
                                    if tt.lines[tt.patterns[pat as usize].line as usize].mode.bit() & modes != 0
                                        && tt.pattern_flags(pat)[pos as usize] & FLAG_NO_DROPOFF == 0
                                    {
                                        let e = m.entry(pat).or_insert(pos);
                                        if pos > *e {
                                            *e = pos;
                                        }
                                    }
                                }
                            }
                            m
                        });
                        if unv_egr_pats.is_empty() {
                            continue;
                        }
                        let t_arr = self.live_arr(p.trip, p.date, p.to, live) + margin as i64;
                        let starts: Vec<(StopIdx, i64)> = self
                            .near(&lw_dummy, p_stops[p.to], NEAR_WALK_S)
                            .into_iter()
                            .map(|(s, w)| (s, t_arr + w))
                            .collect();
                        let start_map: FxHashMap<StopIdx, i64> = starts.iter().copied().collect();
                        let mut start_pats: FxHashMap<PatternIdx, u16> = FxHashMap::default();
                        for &(ss, ok_from) in &starts {
                            if ok_from > by {
                                continue;
                            }
                            for &(pat, pos) in tt.stop_patterns(ss) {
                                if unv_egr_pats.get(&pat).is_some_and(|&max_ep| pos < max_ep)
                                    && tt.pattern_flags(pat)[pos as usize] & FLAG_NO_PICKUP == 0
                                {
                                    let e = start_pats.entry(pat).or_insert(pos);
                                    if pos < *e {
                                        *e = pos;
                                    }
                                }
                            }
                        }
                        for (&pat, &min_sp) in &start_pats {
                            let max_ep = unv_egr_pats[&pat] as usize;
                            let (ps, flags) = (tt.pattern_stops(pat), tt.pattern_flags(pat));
                            let lim = max_ep.min(ps.len().saturating_sub(1));
                            for pos in (min_sp as usize)..lim {
                                if flags[pos] & FLAG_NO_PICKUP != 0 {
                                    continue;
                                }
                                let Some(&ok_from) = start_map.get(&ps[pos]) else { continue };
                                if ok_from > by {
                                    continue;
                                }
                                evs.clear();
                                board.pattern_departures(
                                    pat,
                                    pos as u16,
                                    (ok_from - base) as Secs,
                                    (by - base) as Secs,
                                    &mut evs,
                                );
                                for ev in &evs {
                                    if ev.cancelled || rides.iter().any(|y| y.trip == ev.trip) {
                                        continue;
                                    }
                                    for k in (pos + 1)..=max_ep.min(ps.len() - 1) {
                                        let es = ps[k];
                                        if flags[k] & FLAG_NO_DROPOFF != 0
                                            || to_lazy.is_verified(es, reach)
                                            || self.skipped(ev.trip, ev.date, k, live)
                                        {
                                            continue;
                                        }
                                        if let Some(&lb) = egr_map.get(&es) {
                                            if self.live_arr(ev.trip, ev.date, k, live) + lb as i64 <= by {
                                                need_egr.push(es);
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    (None, true) => {
                        let Some((dep, walked)) = leave else { continue };
                        let acc_lim = (walked + NEAR_WALK_S).min(reach as i64) as Secs;
                        let by = journey_arr + LAST_SLACK_S;
                        let common = direct_common.get_or_insert_with(|| {
                            let mut acc_pats: FxHashMap<PatternIdx, u16> = FxHashMap::default();
                            for &(sa, lb) in &acc_cands {
                                if lb > max_direct_acc_lim {
                                    continue;
                                }
                                for &(pat, pos) in tt.stop_patterns(sa) {
                                    if tt.lines[tt.patterns[pat as usize].line as usize].mode.bit() & modes != 0
                                        && tt.pattern_flags(pat)[pos as usize] & FLAG_NO_PICKUP == 0
                                    {
                                        let e = acc_pats.entry(pat).or_insert(pos);
                                        if pos < *e {
                                            *e = pos;
                                        }
                                    }
                                }
                            }
                            let mut common_pats: FxHashMap<PatternIdx, (u16, u16)> = FxHashMap::default();
                            for &(se, _) in &egr_cands {
                                for &(pat, pos) in tt.stop_patterns(se) {
                                    if let Some(&min_sp) = acc_pats.get(&pat) {
                                        if pos > min_sp && tt.pattern_flags(pat)[pos as usize] & FLAG_NO_DROPOFF == 0 {
                                            let e = common_pats.entry(pat).or_insert((min_sp, pos));
                                            if pos > e.1 {
                                                e.1 = pos;
                                            }
                                        }
                                    }
                                }
                            }
                            common_pats.into_iter().map(|(p, (a, b))| (p, a, b)).collect()
                        });
                        for &(pat, min_sp, max_ep) in common.iter() {
                            let (ps, flags) = (tt.pattern_stops(pat), tt.pattern_flags(pat));
                            let lim = (max_ep as usize).min(ps.len());
                            let any_unv = (min_sp as usize..lim).any(|k| {
                                acc_map.get(&ps[k]).is_some_and(|&lb| lb <= acc_lim)
                                    && !from_lazy.is_verified(ps[k], reach)
                            }) || (min_sp as usize + 1..=lim.min(ps.len().saturating_sub(1))).any(|k| {
                                egr_map.contains_key(&ps[k]) && !to_lazy.is_verified(ps[k], reach)
                            });
                            if !any_unv {
                                continue;
                            }
                            for pos in (min_sp as usize)..lim {
                                if flags[pos] & FLAG_NO_PICKUP != 0 {
                                    continue;
                                }
                                let sa = ps[pos];
                                let Some(&lb_a) = acc_map.get(&sa).filter(|&&lb| lb <= acc_lim) else { continue };
                                let ok_from = dep + lb_a as i64;
                                if ok_from > by {
                                    continue;
                                }
                                evs.clear();
                                board.pattern_departures(
                                    pat,
                                    pos as u16,
                                    (ok_from - base) as Secs,
                                    (by - base) as Secs,
                                    &mut evs,
                                );
                                for ev in &evs {
                                    if ev.cancelled || rides.iter().any(|y| y.trip == ev.trip) {
                                        continue;
                                    }
                                    for k in (pos + 1)..=lim.min(ps.len().saturating_sub(1)) {
                                        if flags[k] & FLAG_NO_DROPOFF != 0
                                            || self.skipped(ev.trip, ev.date, k, live)
                                        {
                                            continue;
                                        }
                                        let se = ps[k];
                                        if let Some(&lb_e) = egr_map.get(&se) {
                                            if self.live_arr(ev.trip, ev.date, k, live) + lb_e as i64 <= by {
                                                if !from_lazy.is_verified(sa, reach) {
                                                    need_acc.push(sa);
                                                }
                                                if !to_lazy.is_verified(se, reach) {
                                                    need_egr.push(se);
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    (Some(_), false) => {}
                }
            }
        }
        from_lazy.prefetch_walk_corridors(&need_acc, reach);
        to_lazy.prefetch_walk_corridors(&need_egr, reach);
        if self.short() {
            from_lazy.commit();
            to_lazy.commit();
            return Err(SHORT.into());
        }
        from_lazy.verify_many(&need_acc, reach);
        to_lazy.verify_many(&need_egr, reach);
        if self.short() {
            from_lazy.commit();
            to_lazy.commit();
            return Err(SHORT.into());
        }
        Ok(())
    }

    pub fn walk_direct(&self, req: &pb::WalkRequest, time: Option<Moment>) -> Result<pb::Walk, String> {
        let opt = wire::options(req.options.as_ref());
        let (profile, now) = (
            WalkProfile { at: time.map(Moment::walk_time), ..profile_from(&opt) },
            time.unwrap_or_else(Moment::now).unix(),
        );
        let (from_r, to_r): (wire::PlaceRef, wire::PlaceRef) =
            (req.from.clone().map(Into::into).unwrap_or_default(), req.to.clone().map(Into::into).unwrap_or_default());
        let end = |r: &wire::PlaceRef| -> Result<WalkEnd, String> {
            if let Some(q) = r.quay.as_deref().filter(|q| !q.is_empty()) {
                return Ok(self.stop_end(*self.quays_of(q).first().ok_or_else(|| format!("unknown quay {q}"))?));
            }
            let p = self.resolve(r)?;
            let end = match (p.station, r.exact, self.walk.as_ref()) {
                (_, _, None) => End::exact(p.pos, None),
                (_, true, Some(w)) => End::free(w, self.doors.as_ref(), p.pos, &profile),
                (Some(_), false, Some(w)) => End::station(w, self.doors.as_ref(), p.pos, &profile),
                (None, false, Some(_)) => self.place_end(p.pos, &profile, Some(p.place.name.as_str())),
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
            let margin = opt.transfer_margin_s.clamp(0, 1800) as i64;
            let mut out = self
                .change_walk(&w, sa, sb, room as i64, margin, &profile, opt.flatter_changes, footpath.is_none(), None)
                .unwrap_or(w);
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

/// Exact elementary departure intervals `(a, b, max_dur, cap_arr)` on `[w_from, top[want-1].dep]`
/// where a `long` journey `j` can survive `with_long_walks` against every `k in near_ref`.
fn far_intervals(
    near_ref: &[Journey],
    w_from: Secs,
    want: usize,
    q_max_arr: Option<Secs>,
) -> Vec<(Secs, Secs, Secs, Option<Secs>)> {
    if near_ref.len() < want {
        return Vec::new();
    }
    let t_end = near_ref[want - 1].dep;
    if t_end < w_from {
        return Vec::new();
    }
    let mut pts: Vec<Secs> = Vec::with_capacity(near_ref.len() * 3 + 2);
    pts.push(w_from);
    pts.push(t_end.saturating_add(1));
    for k in near_ref {
        for p in [k.dep.saturating_add(1), k.dep.saturating_add(LONG_WALK_SAVES)] {
            if p > w_from && p <= t_end {
                pts.push(p);
            }
        }
    }
    pts.sort_unstable();
    pts.dedup();
    let mut ivs = Vec::with_capacity(pts.len());
    for w in pts.windows(2) {
        let (a, b) = (w[0], w[1] - 1);
        if b < a {
            continue;
        }
        let arr_cap = near_ref
            .iter()
            .filter(|k| k.dep >= b)
            .map(|k| k.arr - LONG_WALK_SAVES)
            .min()
            .unwrap_or(Secs::MAX);
        let flat_cap = near_ref
            .iter()
            .filter(|k| k.dep < a && b < k.dep.saturating_add(LONG_WALK_SAVES))
            .map(|k| (k.arr - k.dep) - LONG_WALK_SAVES)
            .min()
            .unwrap_or(Secs::MAX);
        let cap = arr_cap.min(b.saturating_add(flat_cap));
        let cap = q_max_arr.map_or(cap, |m| m.min(cap));
        let max_dur = flat_cap.min(arr_cap.saturating_sub(a)).min(cap.saturating_sub(a));
        if max_dur >= 0 && cap >= a {
            ivs.push((a, b, max_dur, Some(cap)));
        }
    }
    ivs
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

fn flatter_way(
    quick: &wire::WalkOut,
    flat: &wire::WalkOut,
    room: i64,
    in_hand: i64,
    less: u32,
) -> Option<pb::FlatterWay> {
    if flat.walk.approximate {
        return None;
    }
    let drawn = flat.drawn_s?;
    let extra = (drawn - quick.drawn_s?).max(0);
    if (flat.walk.climb_m + less > quick.walk.climb_m && less > 0)
        || (i64::from(quick.walk.duration_s) + extra).max(drawn) + in_hand > room
    {
        return None;
    }
    Some(pb::FlatterWay {
        extra_s: wire::secs(extra),
        less_climb_m: quick.walk.climb_m.saturating_sub(flat.walk.climb_m),
    })
}

#[derive(Debug, PartialEq)]
enum AvoidChoice {
    Flatter(pb::FlatterWay),
    AsItIs,
    Quicker,
}

fn avoid_choice(quick: &wire::WalkOut, w: &wire::WalkOut, room: i64, untight: i64) -> AvoidChoice {
    match flatter_way(quick, w, room, untight, 0) {
        Some(f) if f.extra_s > 0 || f.less_climb_m > 0 => AvoidChoice::Flatter(f),
        Some(_) => AvoidChoice::AsItIs,
        None => AvoidChoice::Quicker,
    }
}

fn as_drawn(mut o: wire::WalkOut, room: i64) -> wire::WalkOut {
    let (dur, d) = (i64::from(o.walk.duration_s), o.drawn_s.unwrap_or_else(|| i64::from(o.walk.duration_s)));
    if o.walk.official_min_s.is_none() && ((d > room && d > dur) || (dur > room && d < dur)) {
        set_walk_time(&mut o.walk, None, d);
    }
    o
}

fn retimed(mut w: wire::WalkOut, quick_s: i64, f: pb::FlatterWay) -> wire::WalkOut {
    set_walk_time(&mut w.walk, None, quick_s + i64::from(f.extra_s));
    w.walk.flatter = (f.less_climb_m >= 5).then_some(f);
    w
}

/// Assess the actual alighting and boarding calls, including live platform changes.
/// Only a single transfer directly between rides can be measured through a station.
fn assess_transfers(
    stations: Option<&crate::stations::Stations>,
    legs: &[pb::Leg],
    profile: &WalkProfile,
    said: &mut pb::JourneySaid,
    alerts: &mut Vec<pb::JourneyAlert>,
    memo: Option<&PlanMemo>,
) {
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
        if let Some(s) = stations {
            s.assess(a, b, profile, c, memo.map(|m| &m.stations));
        }
        let level = c.level();
        let spare = c.station_walk.as_ref().map(|w| w.spare_s).or(c.spare_s).unwrap_or_default();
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

#[derive(Clone, Copy)]
struct Ride {
    trip: TripIdx,
    date: Date,
    from: usize,
    to: usize,
    stay: bool,
    onboard: bool,
}
impl Ride {
    fn from_leg(l: Leg) -> Option<Ride> {
        match l {
            Leg::Ride { trip, date, from_pos, to_pos, stay_seated, onboard, .. } => {
                Some(Ride { trip, date, from: from_pos as usize, to: to_pos as usize, stay: stay_seated, onboard })
            }
            _ => None,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
struct Shared {
    p: usize,
    q: usize,
    walk: i64,
    spare: i64,
    planned: bool,
}

fn change_rank(c: &Shared) -> (bool, i64, i64, usize) {
    (c.spare < COMFORT_S, c.walk, -c.spare.min(COMFORT_S), c.p)
}
fn sends_change_stops(all: &[Shared], sa: &[StopIdx], sb: &[StopIdx]) -> bool {
    all.iter().filter(|c| c.spare >= 0 || c.planned).count() >= 2
        || all.iter().any(|c| c.planned && c.walk == 0 && sa[c.p] == sb[c.q])
}

fn walk_way(dep: i64, at: i64, walk_s: i64) -> pb::OtherWay {
    pb::OtherWay {
        way: Some(pb::other_way::Way::Walk(pb::OtherWalk {})),
        walk_s: wire::secs(walk_s),
        dep: wire::ts(dep),
        arr: wire::ts(at),
    }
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
    fn skipped(&self, trip: TripIdx, date: Date, pos: usize, live: Option<&dyn LiveView>) -> bool {
        live.and_then(|l| l.trip(date, trip)).is_some_and(|l| l.is_skipped(pos))
    }
    fn call(&self, trip: TripIdx, date: Date, pos: usize, live: Option<&dyn LiveView>) -> pb::StopCall {
        self.stop_call(trip, date, pos, live.and_then(|l| l.trip(date, trip)))
    }
    fn walk_s(&self, lw: &Leeway, a: StopIdx, b: StopIdx) -> Option<i64> {
        if a == b {
            Some(0)
        } else {
            lw.footpaths.get(a, b).map(|(v, f)| walk_secs(v as f32, f as f32, lw.speed).ceil() as i64)
        }
    }
    fn near(&self, lw: &Leeway, s: StopIdx, limit: i64) -> Vec<(StopIdx, i64)> {
        let mut v = vec![(s, 0)];
        for (t, var_m, fix_s) in lw.footpaths.from(s) {
            let w = walk_secs(var_m as f32, fix_s as f32, lw.speed).ceil() as i64;
            if t != s && w <= limit {
                v.push((t, w));
            }
        }
        v
    }
    fn best_alight(
        &self,
        trip: TripIdx,
        date: Date,
        start: usize,
        ends: &FxHashMap<StopIdx, i64>,
        by: i64,
        live: Option<&dyn LiveView>,
    ) -> Option<(i64, usize, i64)> {
        let pat = self.tt.trips[trip as usize].pattern;
        let (ps, flags) = (self.tt.pattern_stops(pat), self.tt.pattern_flags(pat));
        (start..ps.len())
            .filter(|&k| flags[k] & FLAG_NO_DROPOFF == 0 && !self.skipped(trip, date, k, live))
            .filter_map(|k| ends.get(&ps[k]).map(|&w| (self.live_arr(trip, date, k, live) + w, k, w)))
            .min()
            .filter(|&(at, _, _)| at <= by)
    }

    pub fn add_leeway(&self, j: &Journey, out: &mut pb::Journey, lw: &Leeway) {
        let rides: Vec<Ride> = j.legs.iter().copied().filter_map(Ride::from_leg).collect();
        let at: Vec<usize> = out
            .legs
            .iter()
            .enumerate()
            .filter(|(_, l)| matches!(l.kind, Some(pb::leg::Kind::Ride(_))))
            .map(|(i, _)| i)
            .collect();
        if rides.len() != at.len() || rides.is_empty() {
            return;
        }
        let base = time::to_unix(lw.date, 0);
        let leave = j.legs.iter().find_map(|l| match *l {
            Leg::Access { dep, arr, .. } => Some((base + dep as i64, (arr - dep) as i64)),
            _ => None,
        });
        let mut walks = Vec::new();
        for l in &j.legs {
            match *l {
                Leg::Ride { .. } => walks.push(0),
                Leg::Transfer { dep, arr, .. } => {
                    if let Some(w) = walks.last_mut() {
                        *w = (arr - dep) as i64;
                    }
                }
                _ => {}
            }
        }
        for (k, (&li, r)) in at.iter().zip(&rides).enumerate() {
            let in_run = r.stay || rides.get(k + 1).is_some_and(|x| x.stay);
            let ways = if !(r.onboard || in_run) {
                self.other_ways(lw, &rides, k, leave, base + j.arr as i64)
            } else {
                Vec::new()
            };
            let changes = rides.get(k + 1).filter(|x| !x.stay).map_or_else(Vec::new, |nx| {
                self.change_stops(lw, r, nx, self.trip_stops(r.trip), self.trip_stops(nx.trip), walks[k])
            });
            if let Some(pb::leg::Kind::Ride(leg)) = &mut out.legs[li].kind {
                (leg.other_ways, leg.change_stops) = (ways, changes);
            }
        }
    }

    fn other_ways(
        &self,
        lw: &Leeway,
        rides: &[Ride],
        i: usize,
        leave: Option<(i64, i64)>,
        journey_arr: i64,
    ) -> Vec<pb::OtherWay> {
        let (tt, last, prev) = (&self.tt, i + 1 == rides.len(), i.checked_sub(1).map(|k| rides[k]));
        let starts: Vec<(StopIdx, i64, i64)> = match prev {
            Some(p) => {
                let t = self.live_arr(p.trip, p.date, p.to, lw.live) + lw.margin as i64;
                self.near(lw, self.trip_stops(p.trip)[p.to], NEAR_WALK_S)
                    .into_iter()
                    .map(|(s, w)| (s, t + w, w))
                    .collect()
            }
            None => {
                let Some((dep, walked)) = leave else { return Vec::new() };
                lw.access
                    .iter()
                    .filter(|&&(_, s)| (s as i64) <= walked + NEAR_WALK_S)
                    .map(|&(s, secs)| (s, dep + secs as i64, secs as i64))
                    .collect()
            }
        };
        if starts.is_empty() {
            return Vec::new();
        }
        let margin_drop = if last { 0 } else { lw.margin as i64 };
        let (ends, by): (FxHashMap<StopIdx, i64>, i64) = if last {
            (lw.egress.iter().map(|&(s, secs)| (s, secs as i64)).collect(), journey_arr + LAST_SLACK_S)
        } else {
            let nx = rides[i + 1];
            let at = self.trip_stops(nx.trip)[nx.from];
            let to_it = self.near(lw, at, NEAR_WALK_S).into_iter().filter_map(|(s, _)| {
                self.walk_s(lw, s, at).filter(|&w| w <= NEAR_WALK_S).map(|w| (s, w + margin_drop))
            });
            (to_it.collect(), self.live_dep(nx.trip, nx.date, nx.from, lw.live))
        };
        enum CandKind {
            Ride { trip: TripIdx, date: Date, pos: usize, k: usize, walk_s: i64 },
            Stay { trip: TripIdx, date: Date, k: usize, walk_s: i64 },
            Walk { walk_s: i64 },
        }
        struct CandWay<'t> {
            at: i64,
            dep: i64,
            group: (u8, &'t str, &'t str, StationIdx, StationIdx),
            kind: CandKind,
        }
        let line_key = |trip: TripIdx| -> (&str, &str) {
            let line = tt.trip_line(trip);
            let internal = matches!(line.mode, Mode::Funicular | Mode::Cableway | Mode::Lift)
                && line.name.len() >= 3
                && line.name.chars().all(|c| c.is_ascii_digit());
            (line.category.as_str(), if internal { "" } else { line.name.as_str() })
        };
        let (mut found, ready): (Vec<CandWay<'_>>, FxHashMap<StopIdx, (i64, i64)>) =
            (Vec::new(), starts.iter().map(|&(s, t, w)| (s, (t, w))).collect());
        let (first, base) = (starts.iter().map(|&(_, t, _)| t).min().unwrap_or(by), time::to_unix(lw.date, 0));
        if first <= by && !ends.is_empty() {
            // Intersect patterns leaving `starts` with patterns reaching `ends` (avoids scanning thousands of unrelated city lines).
            let mut start_pats: FxHashMap<PatternIdx, u16> = FxHashMap::default();
            for &(ss, ok_from, _) in &starts {
                if ok_from > by {
                    continue;
                }
                for &(pat, pos) in tt.stop_patterns(ss) {
                    if tt.lines[tt.patterns[pat as usize].line as usize].mode.bit() & lw.modes != 0
                        && tt.pattern_flags(pat)[pos as usize] & FLAG_NO_PICKUP == 0
                    {
                        let e = start_pats.entry(pat).or_insert(pos);
                        if pos < *e {
                            *e = pos;
                        }
                    }
                }
            }
            let mut common_pats: FxHashMap<PatternIdx, (u16, u16)> = FxHashMap::default();
            for &es in ends.keys() {
                for &(pat, pos) in tt.stop_patterns(es) {
                    if let Some(&min_sp) = start_pats.get(&pat) {
                        if pos > min_sp && tt.pattern_flags(pat)[pos as usize] & FLAG_NO_DROPOFF == 0 {
                            let e = common_pats.entry(pat).or_insert((min_sp, pos));
                            if pos > e.1 {
                                e.1 = pos;
                            }
                        }
                    }
                }
            }
            let board = self.router.for_date(lw.date, lw.live);
            let mut evs = Vec::new();
            for (&pat, &(min_sp, max_end_pos)) in &common_pats {
                let (ps, flags) = (tt.pattern_stops(pat), tt.pattern_flags(pat));
                let lim = (max_end_pos as usize).min(ps.len());
                for pos in (min_sp as usize)..lim {
                    if flags[pos] & FLAG_NO_PICKUP != 0 {
                        continue;
                    }
                    let Some(&(ok_from, walk_to)) = ready.get(&ps[pos]) else { continue };
                    if ok_from > by {
                        continue;
                    }
                    evs.clear();
                    board.pattern_departures(pat, pos as u16, (ok_from - base) as Secs, (by - base) as Secs, &mut evs);
                    for ev in &evs {
                        if ev.cancelled || rides.iter().any(|y| y.trip == ev.trip) {
                            continue;
                        }
                        let dep = base + ev.live_dep as i64;
                        let Some((at, k, walk_from)) = self.best_alight(ev.trip, ev.date, pos + 1, &ends, by, lw.live)
                        else {
                            continue;
                        };
                        let (cat, name) = line_key(ev.trip);
                        found.push(CandWay {
                            at,
                            dep,
                            group: (0, cat, name, self.stop_station(ps[pos]), self.stop_station(ps[k])),
                            kind: CandKind::Ride {
                                trip: ev.trip,
                                date: ev.date,
                                pos,
                                k,
                                walk_s: walk_to + walk_from - margin_drop,
                            },
                        });
                    }
                }
            }
        }
        if let (None, false, Some((leave_at, _))) = (prev, last, leave) {
            let walk = lw
                .access
                .iter()
                .filter_map(|&(s, secs)| ends.get(&s).map(|&w| (secs as i64 + w, secs as i64, w)))
                .min();
            if let Some((w, access, on)) = walk.filter(|&(w, _, _)| leave_at + w <= by) {
                found.push(CandWay {
                    at: leave_at + w,
                    dep: leave_at,
                    group: (2, "", "", 0, 0),
                    kind: CandKind::Walk { walk_s: access - access.min(ACCESS_BUFFER_S as i64) + on - lw.margin as i64 },
                });
            }
        }
        if let Some(p) = prev {
            let ps = self.trip_stops(p.trip);
            if let Some((at, k, w)) = self.best_alight(p.trip, p.date, p.to + 1, &ends, by, lw.live) {
                let off = self.live_arr(p.trip, p.date, k, lw.live);
                found.push(CandWay {
                    at,
                    dep: off,
                    group: (1, "", "", self.stop_station(ps[k]), 0),
                    kind: CandKind::Stay { trip: p.trip, date: p.date, k, walk_s: w - margin_drop },
                });
            }
            let off = self.live_arr(p.trip, p.date, p.to, lw.live);
            if let Some(&w) = ends.get(&ps[p.to]).filter(|&&w| w - margin_drop > 0 && off + w <= by) {
                found.push(CandWay {
                    at: off + w,
                    dep: off,
                    group: (2, "", "", 0, 0),
                    kind: CandKind::Walk { walk_s: w - margin_drop },
                });
            }
        }
        found.sort_by_key(|w| (w.at, w.dep));
        let (mut groups, mut kept) = (Vec::new(), Vec::new());
        for w in found {
            match groups.iter().position(|(g, _)| *g == w.group) {
                Some(g) if groups[g].1 >= PER_GROUP => continue,
                Some(g) => groups[g].1 += 1,
                None if groups.len() >= GROUPS => continue,
                None => groups.push((w.group, 1)),
            }
            let out = match w.kind {
                CandKind::Ride { trip, date, pos, k, walk_s } => pb::OtherWay {
                    way: Some(pb::other_way::Way::Ride(pb::OtherRide {
                        line: Some(self.line_badge(trip)),
                        headsign: tt.str(tt.trips[trip as usize].headsign).to_string(),
                        trip_id: tt.trip_gtfs_id(trip).to_string(),
                        service_date: time::fmt_date(date),
                        board: Some(self.call(trip, date, pos, lw.live)),
                        alight: Some(self.call(trip, date, k, lw.live)),
                    })),
                    walk_s: wire::secs(walk_s),
                    dep: wire::ts(w.dep),
                    arr: wire::ts(w.at),
                },
                CandKind::Stay { trip, date, k, walk_s } => pb::OtherWay {
                    way: Some(pb::other_way::Way::Stay(pb::OtherStay {
                        alight: Some(self.call(trip, date, k, lw.live)),
                        line: Some(self.line_badge(trip)),
                        headsign: tt.str(tt.trips[trip as usize].headsign).to_string(),
                        trip_id: tt.trip_gtfs_id(trip).to_string(),
                        service_date: time::fmt_date(date),
                    })),
                    walk_s: wire::secs(walk_s),
                    dep: wire::ts(w.dep),
                    arr: wire::ts(w.at),
                },
                CandKind::Walk { walk_s } => walk_way(w.dep, w.at, walk_s),
            };
            kept.push(out);
        }
        kept
    }

    fn shared_stops(
        &self,
        lw: &Leeway,
        a: &Ride,
        b: &Ride,
        sa: &[StopIdx],
        sb: &[StopIdx],
        planned_walk: i64,
    ) -> Vec<Shared> {
        let (fa, fb) = (
            self.tt.pattern_flags(self.tt.trips[a.trip as usize].pattern),
            self.tt.pattern_flags(self.tt.trips[b.trip as usize].pattern),
        );
        let limit = planned_walk.max(CHANGE_WALK_S);
        ((if a.onboard { a.from } else { a.from + 1 })..sa.len())
            .filter(|&p| fa[p] & FLAG_NO_DROPOFF == 0 && !self.skipped(a.trip, a.date, p, lw.live))
            .filter_map(|p| {
                let (planned, off) = (p == a.to, self.live_arr(a.trip, a.date, p, lw.live));
                let spare =
                    |q: usize, walk: i64| self.live_dep(b.trip, b.date, q, lw.live) - off - walk - lw.margin as i64;
                if planned {
                    Some(Shared { p, q: b.from, walk: planned_walk, spare: spare(b.from, planned_walk), planned })
                } else {
                    (0..b.to)
                        .filter(|&q| fb[q] & FLAG_NO_PICKUP == 0 && !self.skipped(b.trip, b.date, q, lw.live))
                        .filter_map(|q| {
                            self.walk_s(lw, sa[p], sb[q]).filter(|&w| w <= limit).map(|walk| Shared {
                                p,
                                q,
                                walk,
                                spare: spare(q, walk),
                                planned,
                            })
                        })
                        .min_by_key(|c| (c.spare < 0, change_rank(c)))
                }
            })
            .collect()
    }

    fn change_stops(
        &self,
        lw: &Leeway,
        a: &Ride,
        b: &Ride,
        sa: &[StopIdx],
        sb: &[StopIdx],
        planned_walk: i64,
    ) -> Vec<pb::ChangeStop> {
        let all = self.shared_stops(lw, a, b, sa, sb, planned_walk);
        if !sends_change_stops(&all, sa, sb) {
            return Vec::new();
        }
        all.iter()
            .map(|c| pb::ChangeStop {
                alight: Some(self.call(a.trip, a.date, c.p, lw.live)),
                board: Some(self.call(b.trip, b.date, c.q, lw.live)),
                walk_s: wire::secs(c.walk),
                spare_s: wire::secs(c.spare),
                planned: c.planned,
            })
            .collect()
    }

    pub fn with_leeway(&self, j: &Journey, lw: &Leeway, shape: impl Fn(&Journey) -> pb::Journey) -> pb::Journey {
        let mut moved = j.clone();
        let (j, mut out) = if self.prefer_change_stops(&mut moved, lw) {
            let o = shape(&moved);
            let short = o.legs.iter().any(|l| matches!(&l.kind, Some(pb::leg::Kind::Walk(w)) if w.kind() == pb::WalkKind::Transfer && w.slack_s.is_some_and(|s| s < 0)));
            if short || said::missed(&o) {
                (j, shape(j))
            } else {
                (&moved, o)
            }
        } else {
            (j, shape(j))
        };
        self.add_leeway(j, &mut out, lw);
        out
    }

    pub fn prefer_change_stops(&self, j: &mut Journey, lw: &Leeway) -> bool {
        let (mut moved, base) = (false, time::to_unix(lw.date, 0));
        for i in 0..j.legs.len().saturating_sub(2) {
            let (Some(a), Leg::Transfer { dep: wd, arr: wa, .. }, Some(b)) =
                (Ride::from_leg(j.legs[i]), j.legs[i + 1], Ride::from_leg(j.legs[i + 2]))
            else {
                continue;
            };
            if b.stay {
                continue;
            }
            let (sa, sb) = (self.trip_stops(a.trip), self.trip_stops(b.trip));
            let shared = self.shared_stops(lw, &a, &b, sa, sb, (wa - wd) as i64);
            let Some(best) =
                shared.iter().filter(|c| c.spare >= 0).min_by_key(|c| change_rank(c)).filter(|c| !c.planned).copied()
            else {
                continue;
            };
            let (off, from, to) =
                ((self.live_arr(a.trip, a.date, best.p, lw.live) - base) as Secs, sa[best.p], sb[best.q]);
            let (var_m, fix_s) = if from == to { (0, 0) } else { lw.footpaths.get(from, to).unwrap_or((0, 0)) };
            if let Leg::Ride { to_pos, arr, .. } = &mut j.legs[i] {
                (*to_pos, *arr) = (best.p as u16, off);
            }
            j.legs[i + 1] = Leg::Transfer { from, to, dep: off, arr: off + best.walk as Secs, var_m, fix_s, stay: 0 };
            if let Leg::Ride { from_pos, dep, .. } = &mut j.legs[i + 2] {
                (*from_pos, *dep) = (best.q as u16, (self.live_dep(b.trip, b.date, best.q, lw.live) - base) as Secs);
            }
            moved = true;
        }
        moved
    }

    pub fn fold_other_ways(journeys: &mut Vec<pb::Journey>) {
        let all: Vec<Vec<(&str, &str, u32, u32)>> = journeys
            .iter()
            .map(|j| {
                j.legs
                    .iter()
                    .filter_map(|l| match &l.kind {
                        Some(pb::leg::Kind::Ride(r)) => Some((
                            r.trip_id.as_str(),
                            r.service_date.as_str(),
                            r.from.as_ref()?.seq,
                            r.to.as_ref()?.seq,
                        )),
                        _ => None,
                    })
                    .collect()
            })
            .collect();
        let mut gone = vec![false; journeys.len()];
        for x in 0..journeys.len() {
            if gone[x] || all[x].is_empty() {
                continue;
            }
            let Some(pb::leg::Kind::Ride(lastx)) = journeys[x]
                .legs
                .iter()
                .rev()
                .find_map(|l| l.kind.as_ref().filter(|k| matches!(k, pb::leg::Kind::Ride(_))))
            else {
                continue;
            };
            let (ways, rx, n) = (&lastx.other_ways, &all[x], all[x].len());
            for y in 0..journeys.len() {
                let (jx, jy, ry) = (&journeys[x], &journeys[y], &all[y]);
                if y == x || gone[y] || !(jy.arr > jx.arr || (jy.arr == jx.arr && jy.transfers >= jx.transfers)) {
                    continue;
                }
                let covered = ways.iter().any(|w| match &w.way {
                    Some(pb::other_way::Way::Ride(wr)) => {
                        ry.len() == n
                            && rx[..n - 1] == ry[..n - 1]
                            && wr.trip_id == ry[n - 1].0
                            && wr.service_date == ry[n - 1].1
                            && wr.board.as_ref().map(|b| b.seq) == Some(ry[n - 1].2)
                            && wr.alight.as_ref().map(|a| a.seq) == Some(ry[n - 1].3)
                    }
                    Some(pb::other_way::Way::Stay(ws)) => {
                        n >= 2
                            && ry.len() == n - 1
                            && rx[..n - 2] == ry[..n - 2]
                            && (rx[n - 2].0, rx[n - 2].1, rx[n - 2].2) == (ry[n - 2].0, ry[n - 2].1, ry[n - 2].2)
                            && ws.alight.as_ref().map(|a| a.seq) == Some(ry[n - 2].3)
                    }
                    _ => ry.len() == n - 1 && rx[..n - 1] == ry[..n - 1],
                });
                gone[y] |= covered;
            }
        }
        let mut keep = gone.into_iter().map(|g| !g);
        journeys.retain(|_| keep.next().unwrap_or(true));
    }
}

#[cfg(test)]
mod station_tests;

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
    fn change(secs: i64, drawn: i64, climb: u32) -> wire::WalkOut {
        wire::WalkOut {
            walk: pb::Walk {
                kind: pb::WalkKind::Transfer as i32,
                from: pt("A"),
                to: pt("B"),
                dep: 1000,
                arr: (1000 + secs) as u32,
                duration_s: secs as i32,
                distance_m: 300,
                climb_m: climb,
                step_free: true,
                ..Default::default()
            },
            unsure_end: false,
            drawn_s: Some(drawn),
        }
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
        app.journey(
            &journey,
            date,
            &app.stop_end(0),
            &app.stop_end(2),
            None,
            None,
            profile,
            90,
            false,
            1200,
            None,
            None,
            &[],
        )
    }

    #[test]
    fn station_transfer_only_clears_the_step_free_warning_for_a_verified_walk() {
        let mut tt = transfer_timetable();
        tt.start_date = time::date_from_ymd(2026, 12, 28).unwrap();
        tt.set_times(&[590, 600, 610, 607, 617, 627].iter().flat_map(|m| [m * M; 2]).collect::<Vec<_>>());
        tt.stations[0].gtfs_id = "Parentch:1:sloid:3000".into();
        tt.stations[0].name = "Zürich HB".into();
        tt.stations[0].stops.push(1);
        tt.stations[1].stops.clear();
        for (s, (label, lat, lon)) in [(0, ("14", 47.3791343, 8.5366826)), (1, ("41/42", 47.3788266, 8.5387638))] {
            let stop = &mut tt.stops[s];
            stop.station = 0;
            stop.modes = Mode::Rail.bit();
            stop.label = label.into();
            stop.pos = LatLon::from_deg(lat, lon);
        }
        let mut app = App::bare(tt);
        let profile = WalkProfile::step_free(4.7 / 3.6);
        let warnings = |j: &pb::Journey| {
            j.alerts.iter().filter(|a| a.text.starts_with("No step-free way")).map(|a| a.leg).collect::<Vec<_>>()
        };
        assert_eq!(warnings(&transfer_with_egress(&app, &profile)), [Some(1), Some(3)]);
        app.stations = Some(station_tests::models().0);
        let out = transfer_with_egress(&app, &profile);
        // The step-free route takes 252 s. The ordinary one takes 191 s.
        assert_eq!(out.said.as_ref().unwrap().changes[0].station_walk.as_ref().unwrap().duration_s, 252);
        assert!(out.alerts.iter().any(|a| a.leg == Some(1) && a.kind() == pb::AlertKind::TightChange));
        assert_eq!(warnings(&out), [Some(3)]);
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

        let pos = LatLon::from_deg(46.949, 7.439);
        let tt = transfer_timetable();
        let app = App::bare(tt);
        let end = |name: &str, p: LatLon| WalkEnd { name: name.into(), pos: p, stop: None, end: End::exact(p, None) };
        let vias1 = [ViaEnd { to: end("q", pos), from: end("q", pos), station: Some(0), stay: 300 }];
        let from_via = |on: Secs| -> Vec<(u32, u32)> {
            let legs = vec![
                Leg::ToVia { via: 0, from: NONE, dep: 600 * M, arr: 620 * M },
                Leg::FromVia { via: 0, to: 0, dep: on, arr: on },
            ];
            let j = Journey { dep: 600 * M, arr: on, transfers: 0, legs };
            let shown = app.journey(
                &j,
                0,
                &end("home", pos),
                &end("c", pos),
                None,
                None,
                &WalkProfile::normal(1.3),
                120,
                false,
                1200,
                None,
                None,
                &vias1,
            );
            shown
                .legs
                .iter()
                .filter_map(|l| match &l.kind {
                    Some(pb::leg::Kind::Walk(w)) if w.kind() == pb::WalkKind::FromVia => Some((w.dep, w.arr)),
                    _ => None,
                })
                .collect()
        };
        let after = wire::ts(time::to_unix(0, 625 * M));
        assert_eq!((from_via(625 * M), from_via(622 * M)), (vec![], vec![(after, after)]));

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
                false,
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
        let (w, kept) = shape(36270);
        assert!(!kept, "{} {}", w.dep, w.arr);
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
    fn flatter_change_avoid_and_drawn_timing() {
        let (quick, flat) = (change(240, 240, 20), change(240, 330, 4));
        let f = flatter_way(&quick, &flat, 420, 60, 5).unwrap();
        assert_eq!((f.extra_s, f.less_climb_m), (90, 16));
        let w = retimed(flat.clone(), i64::from(quick.walk.duration_s), f);
        assert!(w.walk.duration_s == 330 && w.walk.arr == 1330 && w.walk.flatter.is_some());
        assert!(flatter_way(&quick, &flat, 389, 60, 5).is_none() && flatter_way(&quick, &flat, 330, 0, 0).is_some());
        assert!(flatter_way(&quick, &change(240, 300, 17), 900, 60, 5).is_none());
        let mut none = flat.clone();
        none.walk.approximate = true;
        assert!(flatter_way(&quick, &none, 900, 60, 5).is_none());

        let (quick, flat) = (change(185, 185, 20), change(185, 350, 2));
        assert!(
            matches!(avoid_choice(&quick, &flat, 390, 30), AvoidChoice::Flatter(f) if f.extra_s == 165 && f.less_climb_m == 18)
        );
        assert_eq!(
            (avoid_choice(&quick, &flat, 300, 30), avoid_choice(&quick, &change(185, 185, 20), 300, 30)),
            (AvoidChoice::Quicker, AvoidChoice::AsItIs)
        );

        let o = as_drawn(change(120, 240, 0), 210);
        assert_eq!((o.walk.duration_s, o.walk.arr), (240, 1240));
        assert_eq!(
            (as_drawn(change(120, 200, 0), 210).walk.duration_s, as_drawn(change(594, 554, 0), 555).walk.duration_s),
            (120, 554)
        );
        let mut capped = change(120, 240, 0);
        capped.walk.official_min_s = Some(120);
        assert_eq!(as_drawn(capped, 210).walk.duration_s, 120);

        let (quick, flat) = (change(120, 540, 15), change(120, 600, 2));
        let f = flatter_way(&quick, &flat, 700, 60, 5).unwrap();
        assert_eq!(retimed(flat.clone(), i64::from(quick.walk.duration_s), f).walk.duration_s, 180);
        assert!(flatter_way(&quick, &flat, 300, 60, 5).is_none());
        assert_eq!(flatter_way(&quick, &change(120, 500, 2), 700, 60, 5).unwrap().extra_s, 0);
    }

    #[test]
    fn after_4h_to_16h_fallback_merges_pareto_and_covers_final_second() {
        let (d, pos_a, pos_b) =
            (time::from_unix(Moment::now().unix()).0, LatLon::from_deg(47.0, 7.0), LatLon::from_deg(47.2, 7.2));
        let mk_stop = |id: &str, station: StationIdx, pos: LatLon| Stop {
            gtfs_id: id.into(),
            sloid: String::new(),
            station,
            pos,
            label: "1".into(),
            sectors: String::new(),
            precision: Precision::Edge,
            compass: -1,
            access: QuayAccess::Unknown,
            modes: Mode::Rail.bit(),
        };
        let mut tt = Timetable {
            start_date: d - 1,
            n_days: 5,
            agencies: vec![Agency { gtfs_id: "11".into(), name: "SBB".into() }],
            lines: vec![
                Line {
                    gtfs_route_id: "l0".into(),
                    name: "RE 1".into(),
                    category: "RE".into(),
                    mode: Mode::Rail,
                    route_type: 100,
                    agency: 0,
                },
                Line {
                    gtfs_route_id: "l1".into(),
                    name: "IC 1".into(),
                    category: "IC".into(),
                    mode: Mode::Rail,
                    route_type: 100,
                    agency: 0,
                },
            ],
            stations: vec![
                Station {
                    gtfs_id: "stA".into(),
                    name: "A".into(),
                    pos: pos_a,
                    didok: 0,
                    stops: vec![0],
                    weight: 1,
                    modes: Mode::Rail.bit(),
                },
                Station {
                    gtfs_id: "stB".into(),
                    name: "B".into(),
                    pos: pos_b,
                    didok: 0,
                    stops: vec![1],
                    weight: 1,
                    modes: Mode::Rail.bit(),
                },
            ],
            stops: vec![mk_stop("sA", 0, pos_a), mk_stop("sB", 1, pos_b)],
            patterns: vec![
                Pattern { line: 0, stops_off: 0, n_stops: 2, trips_off: 0, n_trips: 1 },
                Pattern { line: 1, stops_off: 2, n_stops: 2, trips_off: 1, n_trips: 3 },
            ],
            pattern_stops: vec![0, 1, 0, 1].into(),
            pattern_flags: vec![0; 4].into(),
            strings: ["", "B", "1", "slow-4h", "2", "fast-later", "3", "second-later", "4", "edge-16h"]
                .into_iter()
                .collect(),
            service_words: 1,
            service_bits: vec![u64::MAX].into(),
            stop_pattern_off: vec![0, 2, 4].into(),
            stop_patterns: vec![(0, 0), (1, 0), (0, 1), (1, 1)],
            ..Timetable::default()
        };
        let trip = |pattern, short_name, gtfs_id| Trip {
            pattern,
            service: 0,
            headsign: 1,
            short_name,
            gtfs_id,
            sjyid: 0,
            headway_s: 0,
            flags: 0,
            pad: 0,
        };
        tt.trips = vec![trip(0, 2, 3), trip(1, 4, 5), trip(1, 6, 7), trip(1, 8, 9)].into();
        tt.set_times(&[
            7 * H + 30 * M,
            7 * H + 30 * M,
            12 * H + 30 * M,
            12 * H + 30 * M,
            12 * H,
            12 * H,
            12 * H + 20 * M,
            12 * H + 20 * M,
            13 * H,
            13 * H,
            13 * H + 30 * M,
            13 * H + 30 * M,
            23 * H,
            23 * H,
            23 * H + 20 * M,
            23 * H + 20 * M,
        ]);
        let (app, at) = (App::bare(tt), Moment::try_from(time::to_unix(d, 7 * H)).unwrap());
        let pref = |id: &str| pb::PlaceRef { id: Some(id.into()), ..Default::default() };
        let req = pb::PlanRequest {
            start: Some(pb::plan_request::Start::From(pref("st:stA"))),
            to: Some(pref("st:stB")),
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

    #[test]
    fn change_stop_selection_and_other_ways_folding() {
        let shared = |p: usize, walk: i64, spare: i64| Shared { p, q: p, walk, spare, planned: false };
        let best = |c: &[Shared]| c.iter().filter(|c| c.spare >= 0).min_by_key(|c| change_rank(c)).unwrap().p;
        for (cands, want) in [
            (vec![shared(8, 60, 240), shared(9, 0, 300), shared(10, 0, 360)], 9),
            (vec![shared(8, 60, -60), shared(9, 0, 0), shared(10, 0, 60)], 10),
            (vec![shared(8, 0, 30), shared(9, 90, 200)], 9),
            (vec![shared(8, 0, 130), shared(9, 0, 600)], 8),
        ] {
            assert_eq!(best(&cands), want);
        }
        let (planned, missed) = (
            |p, q, walk| Shared { p, q, walk, spare: 66, planned: true },
            |p, q| Shared { p, q, walk: 0, spare: -60, planned: false },
        );
        for (all, sa, sb, want) in [
            (vec![planned(3, 0, 0)], vec![10, 11, 12, 20], vec![20, 21], true),
            (vec![planned(3, 0, 0), missed(4, 1)], vec![10, 11, 12, 20, 21], vec![20, 21, 22], true),
            (vec![planned(3, 0, 60)], vec![10, 11, 12, 30], vec![31, 32], false),
            (vec![planned(3, 0, 60), missed(4, 1)], vec![10, 11, 12, 30, 32], vec![31, 32, 33], false),
            (vec![planned(3, 0, 0)], vec![10, 11, 12, 30], vec![31, 32], false),
            (
                vec![planned(3, 0, 60), Shared { p: 4, q: 1, walk: 0, spare: 120, planned: false }],
                vec![10, 11, 12, 30, 32],
                vec![31, 32, 33],
                true,
            ),
            (vec![], vec![], vec![], false),
        ] {
            assert_eq!(sends_change_stops(&all, &sa, &sb), want);
        }
        let call = |seq: u32| pb::StopCall { seq, quay: Some(pb::Quay::default()), ..Default::default() };
        let ride = |trip: &str, from: u32, to: u32| pb::Leg {
            kind: Some(pb::leg::Kind::Ride(pb::RideLeg {
                trip_id: trip.into(),
                service_date: "2026-12-03".into(),
                from: Some(call(from)),
                to: Some(call(to)),
                ..Default::default()
            })),
        };
        let journey = |arr: u32, transfers: u32, legs: Vec<pb::Leg>| pb::Journey {
            id: format!("{arr}-{transfers}"),
            arr,
            duration_s: arr as i32,
            transfers,
            legs,
            ..Default::default()
        };
        let with_ways = |mut j: pb::Journey, ways: Vec<pb::OtherWay>| {
            if let Some(pb::leg::Kind::Ride(r)) =
                j.legs.iter_mut().rev().find_map(|l| l.kind.as_mut().filter(|k| matches!(k, pb::leg::Kind::Ride(_))))
            {
                r.other_ways = ways;
            }
            j
        };
        let w_ride = |trip: &str, b: u32, a: u32| pb::OtherWay {
            way: Some(pb::other_way::Way::Ride(pb::OtherRide {
                trip_id: trip.into(),
                service_date: "2026-12-03".into(),
                board: Some(call(b)),
                alight: Some(call(a)),
                ..Default::default()
            })),
            ..Default::default()
        };
        let w_stay = |trip: &str, a: u32| pb::OtherWay {
            way: Some(pb::other_way::Way::Stay(pb::OtherStay {
                trip_id: trip.into(),
                service_date: "2026-12-03".into(),
                alight: Some(call(a)),
                ..Default::default()
            })),
            ..Default::default()
        };
        let w_walk = || pb::OtherWay { way: Some(pb::other_way::Way::Walk(pb::OtherWalk {})), ..Default::default() };
        let mut js = vec![
            with_ways(
                journey(100, 2, vec![ride("70", 0, 9), ride("7", 2, 14), ride("poly", 0, 1)]),
                vec![w_ride("6", 4, 5), w_stay("7", 15), w_walk()],
            ),
            journey(160, 2, vec![ride("70", 0, 9), ride("7", 2, 14), ride("6", 4, 5)]),
            journey(200, 1, vec![ride("70", 0, 9), ride("7", 2, 15)]),
            journey(220, 1, vec![ride("70", 0, 9), ride("7", 2, 14)]),
            journey(300, 1, vec![ride("S4", 0, 3), ride("3", 1, 8)]),
        ];
        App::fold_other_ways(&mut js);
        assert_eq!(js.iter().map(|j| j.arr).collect::<Vec<_>>(), vec![100, 300]);
        for mut pair in [
            vec![
                with_ways(journey(200, 1, vec![ride("70", 0, 9), ride("7", 2, 14)]), vec![w_ride("6", 2, 5)]),
                journey(150, 1, vec![ride("70", 0, 9), ride("6", 2, 5)]),
            ],
            vec![
                with_ways(journey(100, 1, vec![ride("70", 0, 9), ride("7", 2, 14)]), vec![w_ride("6", 2, 5)]),
                journey(160, 1, vec![ride("70", 0, 9), ride("6", 2, 6)]),
            ],
            vec![
                with_ways(journey(100, 1, vec![ride("70", 0, 9), ride("7", 2, 14)]), vec![w_ride("6", 2, 5)]),
                journey(160, 1, vec![ride("70b", 0, 9), ride("6", 2, 5)]),
            ],
        ] {
            App::fold_other_ways(&mut pair);
            assert_eq!(pair.len(), 2);
        }
    }
}
