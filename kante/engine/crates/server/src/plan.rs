//! Journey planning, walk leg geometry, and journey leeway (other ways & change stops).

use crate::moment::Moment;
use crate::state::{level_f, App, Endpoint, Reach};
use crate::{pb, wire};
use kante_core::time::{self, Date, Secs};
use kante_core::*;
use kante_link::ends::{self, End};
use kante_raptor::{Journey, Leg, Onboard, Query};
use kante_walk::StepKind;
use rayon::prelude::*;
use rustc_hash::FxHashMap;
use std::sync::{Arc, OnceLock};
use std::time::Instant;

const LONG_WALK_SAVES: Secs = 30 * 60;
const FARTHEST_REACH: Secs = 90 * 60;
const LONGEST_WALK_M: f32 = 20_000.0;
const NO_STOP: &str = "no public transport stop within walking distance of the destination";
const TIGHT_S: i64 = 90;
const NEAR_WALK_S: i64 = 300;
const CHANGE_WALK_S: i64 = 120;
const COMFORT_S: i64 = 120;
pub const LAST_SLACK_S: i64 = 240;
const PER_GROUP: usize = 3;
const GROUPS: usize = 5;

pub fn profile_from(o: &wire::PlanOptions) -> WalkProfile {
    WalkProfile {
        speed_mps: if o.walk_speed.is_finite() { o.walk_speed.clamp(0.4, 3.0) } else { DEFAULT_SPEED_MPS },
        stairs: match o.stairs.as_str() {
            "never" => StairsPref::Never,
            "avoid" => StairsPref::Avoid,
            _ => StairsPref::Ok,
        },
        escalators: o.escalators && !o.wheelchair,
        lifts: true,
        wheelchair: o.wheelchair,
        hills: match o.hills.as_str() {
            "ignore" => HillsPref::Ignore,
            "avoid" => HillsPref::Avoid,
            _ => HillsPref::Normal,
        },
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
    let starts_alpha = l.name.chars().next().is_some_and(char::is_alphabetic);
    if word.is_empty() || (starts_alpha && l.mode() != pb::Mode::Boat) { l.name.clone() } else { format!("{word} {}", l.name) }
}

pub fn noun_word(noun: pb::QuayNoun) -> &'static str {
    match noun {
        pb::QuayNoun::Track => "platform",
        pb::QuayNoun::Bay => "bay",
        pb::QuayNoun::Pier => "pier",
        _ => "stop",
    }
}

fn mode_mask(o: &wire::PlanOptions) -> u16 {
    match &o.modes {
        None => u16::MAX,
        Some(list) if list.is_empty() => u16::MAX,
        Some(list) => Mode::ALL.iter().filter(|m| list.iter().any(|s| s == m.as_str())).fold(0, |a, m| a | m.bit()),
    }
}

fn step_kind(k: StepKind) -> pb::WalkStepKind {
    match k {
        StepKind::Depart => pb::WalkStepKind::Depart,
        StepKind::Walk => pb::WalkStepKind::Walk,
        StepKind::Cross => pb::WalkStepKind::Cross,
        StepKind::StairsUp => pb::WalkStepKind::StairsUp,
        StepKind::StairsDown => pb::WalkStepKind::StairsDown,
        StepKind::EscalatorUp => pb::WalkStepKind::EscalatorUp,
        StepKind::EscalatorDown => pb::WalkStepKind::EscalatorDown,
        StepKind::Lift => pb::WalkStepKind::Lift,
        StepKind::RampUp => pb::WalkStepKind::RampUp,
        StepKind::RampDown => pb::WalkStepKind::RampDown,
        StepKind::Enter => pb::WalkStepKind::Enter,
        StepKind::Exit => pb::WalkStepKind::Exit,
        StepKind::Platform => pb::WalkStepKind::Platform,
        StepKind::Arrive => pb::WalkStepKind::Arrive,
    }
}

fn door_kind(s: &str) -> pb::DoorKind {
    match s {
        "main" => pb::DoorKind::Main,
        "yes" => pb::DoorKind::Yes,
        "shop" => pb::DoorKind::Shop,
        "home" => pb::DoorKind::Home,
        "staircase" => pb::DoorKind::Staircase,
        "service" => pb::DoorKind::Service,
        "exit" => pb::DoorKind::Exit,
        "emergency" => pb::DoorKind::Emergency,
        "garage" => pb::DoorKind::Garage,
        "private" => pb::DoorKind::Private,
        "addr" => pb::DoorKind::Address,
        _ => pb::DoorKind::Unspecified,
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

pub struct WalkEnd {
    pub name: String,
    pub pos: LatLon,
    pub stop: Option<StopIdx>,
    pub end: End,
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
    fn walk_leg_within(&self, app: &App, kind: pb::WalkKind, a: &WalkEnd, b: &WalkEnd, dep: i64, arr: i64, profile: &WalkProfile, limit: Option<f32>) -> wire::WalkOut {
        let kind_id = match kind {
            pb::WalkKind::Access => 0,
            pb::WalkKind::Egress => 1,
            pb::WalkKind::Transfer => 2,
            _ => return app.walk_leg_within(kind, a, b, dep, arr, profile, limit),
        };
        let key = WalkMemoKey { kind: kind_id, from: a.stop.unwrap_or(NONE), to: b.stop.unwrap_or(NONE), hills: profile.hills as u8, limit: limit.map(f32::to_bits) };
        let cell = self.walks.lock().entry(key).or_insert_with(|| Arc::new(OnceLock::new())).clone();
        let mut out = cell.get_or_init(|| app.walk_leg_within(kind, a, b, dep, arr, profile, limit)).clone();
        out.walk.dep = wire::ts(dep);
        out.walk.arr = wire::ts(arr);
        out.walk.duration_s = wire::secs((arr - dep).max(0));
        if out.walk.approximate {
            if let Some(st) = out.walk.steps.first_mut() {
                st.dur_s = out.walk.duration_s.max(0) as u32;
            }
        }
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
            let wa = a.unwrap_or_else(|_| ca.as_ref().unwrap().get().unwrap());
            let wb = b.unwrap_or_else(|_| cb.as_ref().unwrap().get().unwrap());
            return m.walk_leg_within(app, kind, wa, wb, dep, arr, profile, limit);
        }
        let (ea, eb) = (a.err().map(|s| app.stop_end(s)), b.err().map(|s| app.stop_end(s)));
        let wa = a.unwrap_or_else(|_| ea.as_ref().unwrap());
        let wb = b.unwrap_or_else(|_| eb.as_ref().unwrap());
        app.walk_leg_within(kind, wa, wb, dep, arr, profile, limit)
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
        let station = &self.tt.stations[stop.station as usize];
        let railish = Mode::Rail.bit() | Mode::Metro.bit() | Mode::RackRail.bit() | Mode::Funicular.bit();
        let end = match self.walk.as_ref() {
            Some(w) => End::stop(w, self.doors.as_ref(), stop.pos, self.link(s).map(|l| l.snap()), stop.modes & railish != 0),
            None => End::exact(stop.pos, self.link(s).map(|l| l.snap())),
        };
        WalkEnd { name: station.name.clone(), pos: stop.pos, stop: Some(s), end }
    }

    fn walk_door(&self, door: u32) -> Option<pb::WalkDoor> {
        let ix = self.doors.as_ref()?;
        let d = &ix.doors.doors[door as usize];
        let addr = ix.doors.addr_of(door);
        Some(pb::WalkDoor {
            pos: Some(wire::ll_of(d.pos)),
            kind: door_kind(ix.doors.door_kind(door).as_str()) as i32,
            addr: (!addr.is_empty()).then(|| addr.into_owned()),
            wheelchair: (match ix.doors.door_wheelchair(door) {
                DOOR_WC_YES => pb::Wheelchair::Yes,
                DOOR_WC_NO => pb::Wheelchair::No,
                DOOR_WC_LIMITED => pb::Wheelchair::Limited,
                _ => pb::Wheelchair::Unspecified,
            }) as i32,
        })
    }

    fn walk_point(&self, e: &WalkEnd) -> pb::WalkPoint {
        pb::WalkPoint { name: e.name.clone(), pos: Some(wire::ll_of(e.pos)), quay: e.stop.map(|s| self.quay(s)) }
    }

    pub fn walk_leg(&self, kind: pb::WalkKind, a: &WalkEnd, b: &WalkEnd, dep: i64, arr: i64, profile: &WalkProfile) -> wire::WalkOut {
        let limit = matches!(kind, pb::WalkKind::Access | pb::WalkKind::Egress).then_some((arr - dep).max(0) as f32);
        self.walk_leg_within(kind, a, b, dep, arr, profile, limit)
    }

    #[allow(clippy::too_many_arguments)]
    fn walk_leg_within(&self, kind: pb::WalkKind, a: &WalkEnd, b: &WalkEnd, dep: i64, arr: i64, profile: &WalkProfile, limit: Option<f32>) -> wire::WalkOut {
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
            leg.geometry = wire::path_ll(&[a.pos, a.pos]);
            leg.levels = vec![pb::Floor { level: None }, pb::Floor { level: None }];
            return wire::WalkOut { walk: leg, unsure_end, drawn_s };
        }
        match self.walk.as_ref().and_then(|w| ends::walk_within(w, &a.end, &b.end, profile, limit)) {
            Some(w) => {
                let d = ends::draw(self.doors.as_ref(), &a.end, &b.end, &w);
                let (p, shift) = (&w.path, d.head);
                let last_vertex = d.geometry.len().saturating_sub(1) as u32;
                leg.geometry = wire::path_ll(&d.geometry);
                leg.levels = d.levels.iter().map(|l| pb::Floor { level: level_f(*l) }).collect();
                leg.approx_start = d.approx_start;
                leg.approx_end = d.approx_end;
                leg.network = Some(pb::Range { from: d.head, to: d.path_end });
                leg.door = w.to.door.and_then(|o| self.walk_door(o));
                leg.start_door = w.from.door.and_then(|o| self.walk_door(o));
                leg.no_step_free_door = b.end.no_step_free_door;
                unsure_end = w.from.unsure || w.to.unsure;
                drawn_s = Some(w.secs.ceil() as i64);
                leg.covered = p.covered.iter().map(|&(v0, v1, c)| pb::Covered { kind: cover_kind(c.as_str()) as i32, from: v0 + shift, to: v1 + shift }).collect();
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
                        to: if i + 1 == n_steps { last_vertex } else { s.to + shift },
                    })
                    .collect();
                if let (Some(last), Some(q)) = (leg.steps.last_mut(), leg.to.as_ref().and_then(|t| t.quay.as_ref())) {
                    if last.kind() == pb::WalkStepKind::Arrive {
                        let mut text = match (q.noun(), q.label.is_empty()) {
                            (_, true) | (pb::QuayNoun::Stop | pb::QuayNoun::Edge | pb::QuayNoun::Unspecified, _) => format!("Arrive at the stop {}", q.station_name),
                            (noun, false) => format!("Arrive at {} {}", noun_word(noun), q.label),
                        };
                        if let Some(sec) = q.sectors.as_ref().filter(|_| !q.label.is_empty()) {
                            text.push_str(&format!(", sector {sec}"));
                        }
                        if let Some(side) = &q.side {
                            text.push_str(&format!(" — {}", side.text));
                        }
                        if let Some(l) = q.level.filter(|l| *l != 0.0) {
                            text.push_str(&format!(" (level {})", if l.fract() == 0.0 { format!("{}", l as i32) } else { format!("{l}") }).replace('-', "−"));
                        }
                        last.text = text;
                    }
                }
                if let (Some(last), Some(d)) = (leg.steps.last_mut(), leg.door.as_ref()) {
                    if last.kind() == pb::WalkStepKind::Arrive {
                        last.text = match (&d.addr, d.kind()) {
                            (Some(a), _) => format!("Arrive at the entrance, {a}"),
                            (None, pb::DoorKind::Main) => "Arrive at the main entrance".to_string(),
                            _ => "Arrive at the entrance".to_string(),
                        };
                    }
                }
                leg.distance_m = w.dist_m.round() as u32;
                leg.climb_m = p.climb_m.round() as u32;
                leg.descent_m = p.descent_m.round() as u32;
                leg.stairs_up = p.stairs_up.into();
                leg.stairs_down = p.stairs_down.into();
                leg.lifts = p.lifts.into();
                leg.escalators = p.escalators.into();
                leg.unmapped_level_changes = p.unmapped_level_changes.into();
                leg.closed_m = p.closed_m.round() as u32;
                leg.step_free = d.step_free;
                if kind == pb::WalkKind::Direct {
                    let secs = w.secs.ceil() as i64;
                    leg.duration_s = wire::secs(secs);
                    leg.arr = wire::ts(dep + secs);
                }
            }
            None => {
                let d = a.pos.dist_m(&b.pos);
                leg.approximate = true;
                leg.step_free = false;
                leg.distance_m = (d * 1.35).round() as u32;
                leg.geometry = wire::path_ll(&[a.pos, b.pos]);
                leg.levels = vec![pb::Floor { level: None }, pb::Floor { level: None }];
                if kind == pb::WalkKind::Direct {
                    let secs = (d * 1.35 / speed).ceil() as i64;
                    leg.duration_s = wire::secs(secs);
                    leg.arr = wire::ts(dep + secs);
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
            leg.step_free = false;
            unsure_end = true;
        }
        wire::WalkOut { walk: leg, unsure_end, drawn_s }
    }

    pub fn stop_call(&self, trip: TripIdx, date: Date, pos: usize, live: Option<&TripLive>) -> pb::StopCall {
        let tt = &self.tt;
        let pat = tt.trips[trip as usize].pattern;
        let stops = tt.pattern_stops(pat);
        let flags = tt.pattern_flags(pat)[pos];
        let planned = stops[pos];
        let actual = live.map(|l| l.quay_at(pos)).filter(|&q| q != NONE && q != planned);
        let n = stops.len();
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
    fn ride_leg(&self, trip: TripIdx, date: Date, from_pos: usize, to_pos: usize, stay: bool, onboard: bool, live: Option<&dyn LiveView>) -> pb::RideLeg {
        let tt = &self.tt;
        let t = &tt.trips[trip as usize];
        let tl = live.and_then(|l| l.trip(date, trip));
        let stops = tt.pattern_stops(t.pattern);
        let calls: Vec<pb::StopCall> = (from_pos..=to_pos).map(|p| self.stop_call(trip, date, p, tl)).collect();
        let geometry = wire::polyline(calls.iter().filter_map(|c| c.quay.as_ref()?.pos).map(|p| (p.lat_e7, p.lon_e7)));
        let (path, path_at, straight_hops) = if self.shapes.is_some() {
            let run = crate::liveapi::Run::of_trip(self, trip, date, tl);
            crate::liveapi::run_path(self, &run, from_pos, to_pos).unwrap_or_default()
        } else {
            Default::default()
        };
        let (towards, bearing) = if from_pos + 1 < stops.len() {
            let (a, b) = (&tt.stops[stops[from_pos] as usize], &tt.stops[stops[from_pos + 1] as usize]);
            (Some(tt.stations[b.station as usize].name.clone()), Some(a.pos.bearing_deg(&b.pos).round()))
        } else {
            (None, None)
        };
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
        from_is_station: Option<StationIdx>,
        to_is_station: Option<StationIdx>,
        profile: &WalkProfile,
        margin: Secs,
        flatter: bool,
        longest_walk: Secs,
        live: Option<&dyn LiveView>,
        memo: Option<&PlanMemo>,
    ) -> pb::Journey {
        let tt = &self.tt;
        let ux = |s: Secs| time::to_unix(date, s);
        let walk_leg = |kind: pb::WalkKind, a: Result<&WalkEnd, StopIdx>, b: Result<&WalkEnd, StopIdx>, dep: i64, arr: i64| {
            let limit = matches!(kind, pb::WalkKind::Access | pb::WalkKind::Egress).then_some((arr - dep).max(0) as f32);
            PlanMemo::walk_ends(memo, self, kind, a, b, dep, arr, profile, limit)
        };
        let mut legs: Vec<BuiltLeg> = Vec::with_capacity(j.legs.len());
        let mut changes: Vec<(usize, StopIdx, StopIdx)> = Vec::new();
        let mut alerts: Vec<pb::JourneyAlert> = Vec::new();
        let mut key: u64 = 1469598103934665603;
        let mut mix = |v: u64| key = (key ^ v).wrapping_mul(1099511628211);

        for leg in &j.legs {
            match *leg {
                Leg::Access { to: s, dep, arr } => {
                    if from_is_station == Some(tt.stops[s as usize].station) && arr - dep <= 0 {
                        continue;
                    }
                    let buf = (crate::state::ACCESS_BUFFER_S as i64).min((arr - dep) as i64);
                    if arr - dep > longest_walk {
                        alerts.push(long_walk_alert(legs.len(), &format!("to {}", tt.stations[tt.stops[s as usize].station as usize].name), longest_walk));
                    }
                    let mut w = walk_leg(pb::WalkKind::Access, Ok(from), Err(s), ux(dep), ux(arr) - buf);
                    if let Some(s) = w.drawn_s {
                        let board = ux(arr);
                        let warr = (i64::from(w.walk.dep) + s).min(board);
                        w.walk.duration_s = wire::secs(s);
                        w.walk.arr = wire::ts(warr);
                        w.walk.dep = wire::ts(warr - s);
                    }
                    legs.push(BuiltLeg::Walk(w));
                }
                Leg::Egress { from: s, dep, arr } => {
                    if to_is_station == Some(tt.stops[s as usize].station) && arr - dep <= 0 {
                        continue;
                    }
                    let buf = (crate::state::ACCESS_BUFFER_S as i64).min((arr - dep) as i64);
                    if arr - dep > longest_walk {
                        alerts.push(long_walk_alert(legs.len(), &format!("from {}", tt.stations[tt.stops[s as usize].station as usize].name), longest_walk));
                    }
                    let mut w = walk_leg(pb::WalkKind::Egress, Err(s), Ok(to), ux(dep), ux(arr) - buf);
                    if let Some(s) = w.drawn_s {
                        w.walk.duration_s = wire::secs(s);
                        w.walk.arr = wire::ts(i64::from(w.walk.dep) + s);
                    }
                    legs.push(BuiltLeg::Walk(w));
                }
                Leg::Transfer { from: a, to: b, dep, arr, .. } => {
                    let mut w = walk_leg(pb::WalkKind::Transfer, Err(a), Err(b), ux(dep), ux(arr));
                    w.walk.official_min_s = tt.official_transfer(a, b).map(u32::from);
                    changes.push((legs.len(), a, b));
                    legs.push(BuiltLeg::Walk(w));
                }
                Leg::Ride { trip, date: d, from_pos, to_pos, stay_seated, onboard, .. } => {
                    mix(trip as u64);
                    mix(((d as u64) << 32) | ((from_pos as u64) << 16) | to_pos as u64);
                    legs.push(BuiltLeg::Ride(self.ride_leg(trip, d, from_pos as usize, to_pos as usize, stay_seated, onboard, live)));
                }
            }
        }

        let live_dep = |r: &pb::RideLeg| r.from.as_ref()?.dep.map(i64::from);
        let live_arr = |r: &pb::RideLeg| r.to.as_ref()?.arr.map(i64::from);
        for i in 0..legs.len() {
            let next_dep = match legs.get(i + 1) {
                Some(BuiltLeg::Ride(r)) => live_dep(r),
                _ => None,
            };
            let prev_arr = match i.checked_sub(1).and_then(|p| legs.get(p)) {
                Some(BuiltLeg::Ride(r)) => live_arr(r),
                _ => None,
            };
            if let (Some(nd), Some(&(_, a, b))) = (next_dep, changes.iter().find(|c| c.0 == i)) {
                if let BuiltLeg::Walk(w) = &mut legs[i] {
                    let room = nd - prev_arr.unwrap_or(i64::from(w.walk.dep)) - margin as i64;
                    if let Some(other) = self.change_walk(w, a, b, room, margin as i64, profile, flatter, false, memo) {
                        *w = other;
                    }
                }
            }
            if let BuiltLeg::Walk(w) = &mut legs[i] {
                alerts.extend(unsure_alert(w, Some(i), profile));
                if let Some(nd) = next_dep {
                    let start = prev_arr.unwrap_or(i64::from(w.walk.dep));
                    let m = if w.walk.kind() == pb::WalkKind::Transfer { margin as i64 } else { 0 };
                    let dur = i64::from(w.walk.duration_s);
                    w.walk.slack_s = Some(wire::secs(nd - start - dur - m));
                    if w.walk.kind() == pb::WalkKind::Transfer {
                        let spare = nd - start - dur;
                        let to_name = w.walk.to.as_ref().map_or("", |t| t.name.as_str());
                        if spare < 0 {
                            alerts.push(alert(pb::AlertSeverity::Severe, pb::AlertKind::MissedConnection, Some(i), format!("You will miss this change at {to_name} with the current delays")));
                        } else if spare < TIGHT_S {
                            alerts.push(alert(pb::AlertSeverity::Warning, pb::AlertKind::TightChange, Some(i), format!("Tight change at {to_name}: {spare} s to spare after walking")));
                        } else if let Some(off) = w.walk.official_min_s {
                            if nd - start < i64::from(off) {
                                alerts.push(alert(pb::AlertSeverity::Info, pb::AlertKind::TightChange, Some(i), format!("Change at {to_name} is shorter than the official minimum ({} min)", (off as f32 / 60.0).ceil() as u32)));
                            }
                        }
                        if w.walk.approximate {
                            alerts.push(alert(pb::AlertSeverity::Info, pb::AlertKind::Other, Some(i), format!("Walking time for the change at {to_name} is estimated (path not mapped)")));
                        }
                    }
                }
            }
            if let BuiltLeg::Ride(r) = &legs[i] {
                let line = r.line.as_ref();
                let title = line.map_or_else(String::new, line_title);
                let delay_s = r.from.as_ref().and_then(|f| f.dep.zip(f.aimed_dep)).map_or(0, |(d, a)| i64::from(d) - i64::from(a));
                if r.cancelled {
                    alerts.push(alert(pb::AlertSeverity::Severe, pb::AlertKind::Cancelled, Some(i), format!("{title} to {} is cancelled", r.headsign)));
                } else if delay_s >= 180 {
                    alerts.push(alert(pb::AlertSeverity::Info, pb::AlertKind::Delay, Some(i), format!("{title} is about {} min late", (delay_s as f32 / 60.0).round() as i32)));
                }
                if let Some(from_call) = r.from.as_ref().filter(|f| f.planned_label.is_some()) {
                    if let Some(q) = &from_call.quay {
                        let word = noun_word(q.noun());
                        let mut cap = word.to_string();
                        cap[..1].make_ascii_uppercase();
                        let text = match from_call.planned_label.as_deref().filter(|p| !p.is_empty()) {
                            Some(was) => format!("{cap} changed at {}: now {word} {} (was {was})", q.station_name, q.label),
                            None => format!("{cap} at {}: now {word} {}", q.station_name, q.label),
                        };
                        alerts.push(alert(pb::AlertSeverity::Warning, pb::AlertKind::PlatformChange, Some(i), text));
                    }
                }
            }
        }

        let (mut walk_s, mut walk_m) = (0i64, 0u32);
        for l in &legs {
            if let BuiltLeg::Walk(w) = l {
                walk_s += i64::from(w.walk.duration_s);
                walk_m += w.walk.distance_m;
            }
        }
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
            .collect();
        pb::Journey {
            id: format!("{dep}-{arr}-{key:x}"),
            dep: wire::ts(dep),
            arr: wire::ts(arr),
            duration_s: wire::secs(arr - dep),
            transfers: j.transfers.into(),
            walk_s: wire::secs(walk_s),
            walk_m,
            legs,
            alerts,
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn change_walk(&self, w: &wire::WalkOut, a: StopIdx, b: StopIdx, room: i64, margin: i64, profile: &WalkProfile, flatter: bool, own_time: bool, memo: Option<&PlanMemo>) -> Option<wire::WalkOut> {
        if w.walk.approximate || w.drawn_s.is_none() || self.walk.is_none() {
            return None;
        }
        let walk = |hills: HillsPref, limit: Option<f32>| {
            let mut o = PlanMemo::walk_ends(memo, self, pb::WalkKind::Transfer, Err(a), Err(b), i64::from(w.walk.dep), i64::from(w.walk.arr), &WalkProfile { hills, ..*profile }, limit);
            o.walk.official_min_s = w.walk.official_min_s;
            if let (true, Some(d)) = (own_time, o.drawn_s) {
                o.walk.duration_s = wire::secs(d);
                o.walk.arr = wire::ts(i64::from(o.walk.dep) + d);
            }
            o
        };
        let routed = |o: &wire::WalkOut| !o.walk.approximate && o.drawn_s.is_some();
        let limit = Some(room.max(0) as f32);
        let fit = |hills: HillsPref| Some(walk(hills, limit)).filter(routed).map(|o| as_drawn(o, room));
        let too_long = |o: &wire::WalkOut| i64::from(o.walk.duration_s) > room || o.drawn_s.is_some_and(|d| d > room && (own_time || d > i64::from(o.walk.duration_s)));
        let untight = (TIGHT_S - margin).max(0);
        match profile.hills {
            HillsPref::Avoid => {
                let quick = walk(HillsPref::Normal, limit);
                if !routed(&quick) {
                    return if too_long(w) { fit(HillsPref::Avoid) } else { None };
                }
                match avoid_choice(&quick, w, room, untight) {
                    AvoidChoice::Flatter(f) => Some(retimed(w.clone(), i64::from(quick.walk.duration_s), f)),
                    AvoidChoice::AsItIs => None,
                    AvoidChoice::Quicker => Some(as_drawn(quick, room)),
                }
            }
            hills => {
                let fitted = if too_long(w) { fit(hills) } else { None };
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

    fn direct_walk(&self, from: &WalkEnd, to: &WalkEnd, start: i64, profile: &WalkProfile) -> Option<pb::Journey> {
        let crow = from.pos.dist_m(&to.pos);
        if !(1.0..=3500.0).contains(&crow) {
            return None;
        }
        let w = self.walk_leg(pb::WalkKind::Direct, from, to, start, start, profile);
        if w.walk.duration_s > 50 * 60 {
            return None;
        }
        let alerts = unsure_alert(&w, Some(0), profile).into_iter().collect();
        let (dep, arr, dur, dist) = (w.walk.dep, w.walk.arr, w.walk.duration_s, w.walk.distance_m);
        Some(pb::Journey {
            id: format!("walk-{dep}-{arr}"),
            dep,
            arr,
            duration_s: dur,
            transfers: 0,
            walk_s: dur,
            walk_m: dist,
            alerts,
            legs: vec![pb::Leg { kind: Some(pb::leg::Kind::Walk(w.walk)) }],
        })
    }

    pub fn plan(&self, req: &wire::PlanRequest) -> Result<pb::PlanResponse, String> {
        const FARTHEST: Secs = 60 * 60;
        let nothing = |r: &Result<pb::PlanResponse, String>| match r {
            Ok(p) => p.journeys.is_empty(),
            Err(e) => e == NO_STOP,
        };
        let asked = longest_walk(&req.options);
        let first = self.plan_within(req, asked);
        if !nothing(&first) {
            return first;
        }
        let mut tried = far_reach(req.arrive_by, &profile_from(&req.options), asked, asked);
        for reach in [2 * asked, FARTHEST] {
            if reach > tried && reach <= FARTHEST {
                tried = reach;
                let r = self.plan_within(req, reach);
                if !nothing(&r) {
                    return r;
                }
            }
        }
        first
    }

    fn reach_and_beyond(&self, ep: &Endpoint, profile: &WalkProfile, reach: Secs, far: Secs, to_here: bool) -> (Arc<Reach>, Vec<(StopIdx, Secs)>) {
        if far <= reach {
            return (self.reach(ep, profile, reach, to_here), Vec::new());
        }
        let (near, wide) = self.reach_pair(ep, profile, reach, far, to_here);
        let beyond = wide.stops.iter().copied().filter(|&(s, _)| near.stops.binary_search_by_key(&s, |&(n, _)| n).is_err()).collect();
        (near, beyond)
    }

    fn served(&self, stops: &[(StopIdx, Secs)], around: Moment) -> bool {
        let (tt, day) = (&self.tt, around.service_time().0);
        stops.iter().any(|&(s, _)| {
            tt.stop_patterns(s).iter().any(|&(p, _)| {
                let pat = &tt.patterns[p as usize];
                (pat.trips_off..pat.trips_off + pat.n_trips).any(|t| (day - 1..=day + 2).any(|d| tt.trip_active(t, d)))
            })
        })
    }

    fn plan_within(&self, req: &wire::PlanRequest, reach: Secs) -> Result<pb::PlanResponse, String> {
        let t0 = Instant::now();
        let (tt, opt, now) = (&self.tt, &req.options, Moment::now());
        let asked = match req.page {
            Some(Page::Later(t) | Page::Earlier(t)) => t,
            None => req.time.unwrap_or(now),
        };
        let profile = WalkProfile { at: Some(asked.walk_time()), ..profile_from(opt) };
        let margin = opt.transfer_margin_s.clamp(0, 1800);
        let max_walk = longest_walk(opt);
        let live_arc = self.live_view();
        let live: Option<&dyn LiveView> = live_arc.as_deref();
        let far = far_reach(req.arrive_by, &profile, reach, max_walk);
        let to_ep = self.resolve(&req.to)?;
        let from_ep: Option<Result<Endpoint, String>> = match req.onboard {
            Some(_) => None,
            None => Some(req.from.as_ref().ok_or_else(|| "from is required".to_string()).and_then(|r| self.resolve(r))),
        };
        let ((egress, far_egress), access) = match &from_ep {
            Some(Ok(ep)) => {
                let (e, a) = rayon::join(|| self.reach_and_beyond(&to_ep, &profile, reach, far, true), || self.reach_and_beyond(ep, &profile, reach, far, false));
                (e, Some(a))
            }
            _ => (self.reach_and_beyond(&to_ep, &profile, reach, far, true), None),
        };
        if egress.stops.is_empty() && far_egress.is_empty() {
            return Err(NO_STOP.into());
        }
        let egress_wide: Vec<(StopIdx, Secs)> = egress.stops.iter().copied().chain(far_egress.iter().map(|&(s, secs)| (s, secs + LONG_WALK_SAVES))).collect();
        let (to_near, to_far) = (self.served(&egress.stops, asked), self.served(&far_egress, asked));
        let to_end = WalkEnd { name: to_ep.place.name.clone(), pos: to_ep.pos, stop: None, end: egress.end.clone() };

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
            modes: mode_mask(opt),
            live,
        };

        if let Some(ob) = &req.onboard {
            let (trip, tdate) = crate::grpc::onboard_of(self, ob).map_err(|e| e.1)?;
            let t = req.time.unwrap_or(now).unix();
            let n = tt.pattern_stops(tt.trips[trip as usize].pattern).len();
            let tl = live.and_then(|l| l.trip(tdate, trip));
            let arr_live = |p: usize| time::to_unix(tdate, tt.arr(trip, p)) + tl.map_or(0, |l| l.arr_delay_at(p) as i64);
            let next = match ob.next_seq {
                Some(s) if (1..n).contains(&(s as usize)) => s as usize,
                _ => (1..n).find(|&p| arr_live(p) >= t).ok_or("that trip has already finished")?,
            };
            let (qdate, qsecs) = time::from_unix(t.min(arr_live(next)));
            query.date = qdate;
            query.from = qsecs;
            query.onboard = Some(Onboard { trip, date: tdate, next_pos: next as u16 });
            let journeys = long_walk_search(&[], &far_egress, to_near, to_far, |wide| self.router.plan(&if wide { Query { egress: &egress_wide, ..query } } else { query }));
            let here = &tt.stops[tt.pattern_stops(tt.trips[trip as usize].pattern)[next] as usize];
            let badge = self.line_badge(trip);
            let from_place = pb::Place {
                id: format!("coord:{:.6},{:.6}", here.pos.lat_deg(), here.pos.lon_deg()),
                kind: pb::PlaceKind::Coord as i32,
                name: format!("On board {} to {}", line_title(&badge), tt.str(tt.trips[trip as usize].headsign)),
                pos: Some(wire::ll_of(here.pos)),
                ..Default::default()
            };
            let from_end = WalkEnd { name: from_place.name.clone(), pos: here.pos, stop: None, end: End::exact(here.pos, None) };
            let from_far = |j: &Journey| matches!(j.legs.last(), Some(Leg::Egress { from, .. }) if far_egress.iter().any(|&(f, _)| f == *from));
            let (mut near_n, mut long_n) = (0, 0);
            let shown: Vec<&Journey> = journeys
                .iter()
                .filter(|j| {
                    let n = if from_far(j) { &mut long_n } else { &mut near_n };
                    *n += 1;
                    *n <= 6
                })
                .collect();
            let lw = Leeway { date: qdate, footpaths: query.footpaths, speed: profile.speed_mps, margin, modes: query.modes, live, access: &[], egress: &egress.stops };
            let memo = PlanMemo::default();
            let mut out: Vec<pb::Journey> = shown
                .par_iter()
                .map(|j| self.with_leeway(j, &lw, |j| self.journey(j, qdate, &from_end, &to_end, None, to_ep.station, &profile, margin, opt.flatter_changes, max_walk, live, Some(&memo))))
                .collect();
            keep_forward(&mut out);
            App::fold_other_ways(&mut out);
            return Ok(pb::PlanResponse {
                from: Some(from_place),
                to: Some(to_ep.place),
                journeys: out,
                walk_only: None,
                earlier: None,
                later: None,
                took_ms: t0.elapsed().as_secs_f64() * 1e3,
                realtime: live.is_some(),
            });
        }

        let from_ep: Endpoint = from_ep.ok_or("from is required")??;
        let (access, far_access) = access.unwrap_or_else(|| self.reach_and_beyond(&from_ep, &profile, reach, far, false));
        let from_end = WalkEnd { name: from_ep.place.name.clone(), pos: from_ep.pos, stop: None, end: access.end.clone() };
        query.access = &access.stops;
        let access_wide: Vec<(StopIdx, Secs)> = access.stops.iter().chain(&far_access).copied().collect();
        let access_late: Vec<Secs> = access.stops.iter().map(|_| 0).chain(far_access.iter().map(|_| LONG_WALK_SAVES)).collect();
        let (from_near, from_far) = (self.served(&access.stops, asked), self.served(&far_access, asked));
        let search_near = to_near && from_near;
        let search_wide = (to_far && (from_near || from_far)) || (from_far && to_near);
        let search = |q: &Query, from: Secs, total: Secs, chunks: i32| {
            long_walk_search(&far_access, &far_egress, search_near, search_wide, |wide| match wide {
                true => self.range(&Query { access: &access_wide, access_late: &access_late, egress: &egress_wide, ..*q }, from, total, chunks),
                false => self.range(q, from, total, chunks),
            })
        };

        enum Dir {
            After(i64),
            Before(i64),
            ArriveBy(i64),
        }
        let dir = match req.page {
            Some(Page::Later(t)) => Dir::After(t.unix()),
            Some(Page::Earlier(t)) => Dir::Before(t.unix()),
            None if req.arrive_by => Dir::ArriveBy(asked.unix()),
            None => Dir::After(asked.unix()),
        };
        const WANT: usize = 6;
        let is_far = |far: &[(StopIdx, Secs)], s: StopIdx| far.iter().any(|&(f, _)| f == s);
        let is_long = |j: &Journey| {
            matches!(j.legs.first(), Some(Leg::Access { to, .. }) if is_far(&far_access, *to)) || matches!(j.legs.last(), Some(Leg::Egress { from, .. }) if is_far(&far_egress, *from))
        };
        let (mut picked, mut qdate) = (Vec::new(), 0);
        if search_near || search_wide {
            match dir {
                Dir::After(t) => {
                    let (d, s) = time::from_unix(t);
                    (qdate, query.date) = (d, d);
                    let run_q = |wide: bool, from: Secs, total: Secs, chunks: i32| match wide {
                        true => self.range(&Query { access: &access_wide, access_late: &access_late, egress: &egress_wide, ..query }, from, total, chunks),
                        false => self.range(&query, from, total, chunks),
                    };
                    let (mut near_4h, mut wide_4h) = (None, None);
                    picked = long_walk_search(&far_access, &far_egress, search_near, search_wide, |wide| {
                        let r = run_q(wide, s, 4 * 3600, 4);
                        if wide { wide_4h = Some(r.clone()); } else { near_4h = Some(r.clone()); }
                        r
                    });
                    let safe = picked.iter().filter(|j| j.dep <= s + 4 * 3600 - 1800).count();
                    if picked.iter().filter(|j| j.dep <= s + 4 * 3600 - 1800 && !is_long(j)).count() >= 3 {
                        picked.truncate(safe.max(1).min(picked.len()));
                    } else {
                        picked = long_walk_search(&far_access, &far_egress, search_near, search_wide, |wide| {
                            let mut all = if wide { wide_4h.clone().unwrap_or_default() } else { near_4h.clone().or_else(|| wide_4h.clone()).unwrap_or_default() };
                            all.extend(run_q(wide, s + 4 * 3600 + 1, 12 * 3600 - 1, 3));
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
                        let (d, s) = time::from_unix(t - total as i64);
                        (qdate, query.date) = (d, d);
                        let limit = s + total;
                        let tail = if by_arrival { 0 } else { 2 * 3600 };
                        query.max_arr = by_arrival.then_some(limit);
                        picked = search(&query, s, total + tail, if tail > 0 { 6 } else { 4 }).into_iter().filter(|j| if by_arrival { j.arr <= limit } else { j.dep <= limit }).collect();
                        if picked.iter().filter(|j| !is_long(j)).count() >= 3 {
                            break;
                        }
                    }
                }
            }
        }

        let backwards = matches!(dir, Dir::Before(_) | Dir::ArriveBy(_));
        let (mut long, mut near): (Vec<Journey>, Vec<Journey>) = picked.into_iter().partition(is_long);
        let cut = |js: &mut Vec<Journey>| match backwards {
            true => drop(js.drain(..js.len().saturating_sub(WANT))),
            false => js.truncate(WANT),
        };
        cut(&mut near);
        match (backwards, near.first(), near.last()) {
            (false, _, Some(last)) => long.retain(|j| j.dep <= last.dep),
            (true, Some(first), _) => long.retain(|j| j.dep >= first.dep),
            _ => {}
        }
        cut(&mut long);
        let rescue = !matches!(dir, Dir::ArriveBy(_));
        let (near, near_pages) = page(near, rescue);
        let (long, long_pages) = page(long, rescue);
        let pages = near_pages.or(long_pages);
        let mut picked = near;
        picked.extend(long);
        picked.sort_by_key(|j| (j.dep, j.arr, j.transfers));
        let lw = Leeway { date: qdate, footpaths: query.footpaths, speed: profile.speed_mps, margin, modes: query.modes, live, access: &access.stops, egress: &egress.stops };
        let memo = PlanMemo::default();
        let mut journeys: Vec<pb::Journey> = picked
            .par_iter()
            .map(|j| self.with_leeway(j, &lw, |j| self.journey(j, qdate, &from_end, &to_end, from_ep.station, to_ep.station, &profile, margin, opt.flatter_changes, max_walk, live, Some(&memo))))
            .collect();
        if let Dir::ArriveBy(t) = dir {
            journeys.retain(|j| i64::from(j.arr) <= t);
        }
        keep_forward(&mut journeys);
        App::fold_other_ways(&mut journeys);

        let start = match dir {
            Dir::After(t) => t,
            Dir::Before(t) | Dir::ArriveBy(t) => journeys.last().map_or(t, |j| i64::from(j.dep)),
        };
        let walk_only = req.page.is_none().then(|| self.direct_walk(&from_end, &to_end, start, &profile)).flatten();
        Ok(pb::PlanResponse {
            from: Some(from_ep.place),
            to: Some(to_ep.place),
            journeys,
            walk_only,
            earlier: pages.map(|(first, _)| format!("e:{}", time::to_unix(qdate, first) - 60)),
            later: pages.map(|(_, last)| format!("l:{}", time::to_unix(qdate, last) + 60)),
            took_ms: t0.elapsed().as_secs_f64() * 1e3,
            realtime: live.is_some(),
        })
    }

    pub fn walk_direct(&self, req: &wire::WalkRequest) -> Result<pb::Walk, String> {
        let profile = WalkProfile { at: req.time.map(Moment::walk_time), ..profile_from(&req.options) };
        let now = req.time.unwrap_or_else(Moment::now).unix();
        let end = |r: &wire::PlaceRef| -> Result<WalkEnd, String> {
            if let Some(q) = r.quay.as_deref().filter(|q| !q.is_empty()) {
                let s = *self.quays_of(q).first().ok_or_else(|| format!("unknown quay {q}"))?;
                return Ok(self.stop_end(s));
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
        let (mut ea, eb) = (end(&req.from)?, end(&req.to)?);
        walkable(&ea.pos, &eb.pos)?;
        if let (Some(deg), None) = (req.from.heading.filter(|d| d.is_finite()), ea.stop) {
            ea.end.heading = Some(kante_walk::Heading { at: ea.pos, deg: deg.rem_euclid(360.0) });
        }
        let limit = req.limit_s.filter(|l| l.is_finite() && *l >= 0.0);
        if let (Some(room), Some(sa), Some(sb)) = (limit, ea.stop, eb.stop) {
            let mut w = self.walk_leg(pb::WalkKind::Direct, &ea, &eb, now, now, &profile);
            let footpath = self.footpaths_for(&profile).get(sa, sb);
            if let Some((v, f)) = footpath {
                let secs = walk_secs(v as f32, f as f32, profile.speed_mps).ceil() as i64;
                w.walk.duration_s = wire::secs(secs);
                w.walk.arr = wire::ts(now + secs);
                w.walk.official_min_s = self.tt.official_transfer(sa, sb).map(u32::from);
                if w.walk.approximate {
                    if let Some(st) = w.walk.steps.first_mut() {
                        st.dur_s = secs as u32;
                    }
                }
            }
            let margin = req.options.transfer_margin_s.clamp(0, 1800) as i64;
            let mut out = self.change_walk(&w, sa, sb, room as i64, margin, &profile, req.options.flatter_changes, footpath.is_none(), None).unwrap_or(w);
            out.walk.kind = pb::WalkKind::Direct as i32;
            return Ok(out.walk);
        }
        Ok(self.walk_leg_within(pb::WalkKind::Direct, &ea, &eb, now, now, &profile, limit).walk)
    }
}

pub(crate) fn longest_walk(o: &wire::PlanOptions) -> Secs {
    (o.max_walk_min.clamp(1.0, 90.0) * 60.0) as Secs
}

pub(crate) fn far_reach(arrive_by: bool, profile: &WalkProfile, reach: Secs, longest_walk: Secs) -> Secs {
    if arrive_by || profile.wheelchair || profile.is_step_free() || reach > longest_walk { reach } else { (2 * reach).min(FARTHEST_REACH) }
}

fn walkable(a: &LatLon, b: &LatLon) -> Result<(), String> {
    match a.dist_m(b) {
        d if d <= LONGEST_WALK_M => Ok(()),
        d => Err(format!("too far to walk: {:.1} km as the crow flies (at most {:.0} km)", d / 1000.0, LONGEST_WALK_M / 1000.0)),
    }
}

fn pareto_merge(mut all: Vec<Journey>) -> Vec<Journey> {
    all.sort_by_key(|j| (j.dep, j.arr, j.transfers));
    let dominated = |a: &Journey| all.iter().any(|b| b.dep >= a.dep && b.arr <= a.arr && b.transfers <= a.transfers && (b.dep > a.dep || b.arr < a.arr || b.transfers < a.transfers));
    let keep: Vec<bool> = all.iter().map(|j| !dominated(j)).collect();
    let mut it = keep.into_iter();
    all.retain(|_| it.next().unwrap_or(true));
    all.dedup_by(|a, b| a.dep == b.dep && a.arr == b.arr && a.transfers == b.transfers);
    all
}

fn long_walk_search(far_access: &[(StopIdx, Secs)], far_egress: &[(StopIdx, Secs)], near: bool, wide: bool, mut search: impl FnMut(bool) -> Vec<Journey>) -> Vec<Journey> {
    if !wide {
        return if near { search(false) } else { Vec::new() };
    }
    let is_far = |far: &[(StopIdx, Secs)], s: StopIdx| far.iter().any(|&(f, _)| f == s);
    let mut handicapped = search(true);
    let mut long = Vec::new();
    handicapped.retain_mut(|j| {
        let mut far = false;
        if let Some(Leg::Access { to, dep, .. }) = j.legs.first_mut() {
            if is_far(far_access, *to) {
                *dep += LONG_WALK_SAVES;
                j.dep += LONG_WALK_SAVES;
                far = true;
            }
        }
        if let Some(Leg::Egress { from, arr, .. }) = j.legs.last_mut() {
            if is_far(far_egress, *from) {
                *arr -= LONG_WALK_SAVES;
                j.arr -= LONG_WALK_SAVES;
                far = true;
            }
        }
        if far {
            long.push(j.clone());
        }
        !far
    });
    if long.is_empty() {
        return handicapped;
    }
    with_long_walks(if near { search(false) } else { Vec::new() }, long)
}

fn with_long_walks(near: Vec<Journey>, long: Vec<Journey>) -> Vec<Journey> {
    let worth = |j: &Journey| !near.iter().any(|k| j.dep - k.dep < LONG_WALK_SAVES && (j.dep - k.dep).max(0) + (k.arr - j.arr) < LONG_WALK_SAVES);
    let mut all: Vec<Journey> = long.into_iter().filter(worth).collect();
    all.extend(near);
    all.sort_by_key(|j| (j.dep, j.arr, j.transfers));
    all
}

fn long_walk_alert(leg: usize, whither: &str, longest_walk: Secs) -> pb::JourneyAlert {
    alert(pb::AlertSeverity::Info, pb::AlertKind::LongWalk, Some(leg), format!("The walk {whither} is longer than your maximum walk of {} min", longest_walk / 60))
}

fn flatter_way(quick: &wire::WalkOut, flat: &wire::WalkOut, room: i64, in_hand: i64, less: u32) -> Option<pb::FlatterWay> {
    if flat.walk.approximate {
        return None;
    }
    let drawn = flat.drawn_s?;
    let extra = (drawn - quick.drawn_s?).max(0);
    if (flat.walk.climb_m + less > quick.walk.climb_m && less > 0) || (i64::from(quick.walk.duration_s) + extra).max(drawn) + in_hand > room {
        return None;
    }
    Some(pb::FlatterWay { extra_s: wire::secs(extra), less_climb_m: quick.walk.climb_m.saturating_sub(flat.walk.climb_m) })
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
    let dur = i64::from(o.walk.duration_s);
    let d = o.drawn_s.unwrap_or(dur);
    if o.walk.official_min_s.is_none() && ((d > room && d > dur) || (dur > room && d < dur)) {
        o.walk.duration_s = wire::secs(d);
        o.walk.arr = wire::ts(i64::from(o.walk.dep) + d);
    }
    o
}

fn retimed(mut w: wire::WalkOut, quick_s: i64, f: pb::FlatterWay) -> wire::WalkOut {
    let dur = quick_s + i64::from(f.extra_s);
    w.walk.duration_s = wire::secs(dur);
    w.walk.arr = wire::ts(i64::from(w.walk.dep) + dur);
    w.walk.flatter = (f.less_climb_m >= 5).then_some(f);
    w
}

fn unsure_alert(w: &wire::WalkOut, leg: Option<usize>, profile: &WalkProfile) -> Option<pb::JourneyAlert> {
    (w.unsure_end && (profile.wheelchair || profile.is_step_free())).then(|| {
        let (start, end) = match (w.walk.approx_start.is_some(), w.walk.approx_end.is_some()) {
            (false, false) => (true, true),
            ends => ends,
        };
        let from_name = w.walk.from.as_ref().map_or("", |p| p.name.as_str());
        let to_name = w.walk.to.as_ref().map_or("", |p| p.name.as_str());
        let at = match (w.walk.kind(), start, end) {
            (pb::WalkKind::Transfer, _, _) => format!("for the change at {to_name}"),
            (_, true, true) if from_name != to_name => format!("at {from_name} and at {to_name}"),
            (_, true, _) => format!("at {from_name}"),
            _ => format!("at {to_name}"),
        };
        alert(pb::AlertSeverity::Warning, pb::AlertKind::Other, leg, format!("No step-free way is known {at}: this walk is guessed there (through a building, onto another floor, across a track, or across ground with no mapped way)"))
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

#[derive(Clone, Copy, Debug, PartialEq, serde::Deserialize)]
#[serde(try_from = "String")]
pub enum Page {
    Later(Moment),
    Earlier(Moment),
}

impl TryFrom<String> for Page {
    type Error = String;
    fn try_from(p: String) -> Result<Page, String> {
        let at = |t: &str| -> Result<Moment, String> { Ok(Moment::try_from(t.parse::<i64>().map_err(|_| "bad page")?)?) };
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
    let Some(best) = picked.iter().min_by_key(|j| (j.arr - j.dep, j.transfers)).map(|j| (j.arr - j.dep, j.transfers)) else { return (picked, None) };
    let keep = |j: &Journey| j.transfers <= best.1 || (j.arr - j.dep) as f32 <= best.0 as f32 * 1.5 + 600.0;
    let first_arr = picked.iter().map(|j| j.arr).min().unwrap_or(0);
    let rescued = if !rescue || picked.iter().any(|j| keep(j) && j.arr == first_arr) {
        None
    } else {
        picked.iter().filter(|j| j.arr == first_arr).min_by_key(|j| (j.transfers, -j.dep)).cloned()
    };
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
    all.iter().filter(|c| c.spare >= 0 || c.planned).count() >= 2 || all.iter().any(|c| c.planned && c.walk == 0 && sa[c.p] == sb[c.q])
}

struct Way {
    at: i64,
    dep: i64,
    group: (u8, String, u32, u32),
    out: pb::OtherWay,
}

impl App {
    fn live_arr(&self, trip: TripIdx, date: Date, pos: usize, live: Option<&dyn LiveView>) -> i64 {
        time::to_unix(date, self.tt.arr(trip, pos)) + live.and_then(|l| l.trip(date, trip)).map_or(0, |l| l.arr_delay_at(pos)) as i64
    }
    fn live_dep(&self, trip: TripIdx, date: Date, pos: usize, live: Option<&dyn LiveView>) -> i64 {
        time::to_unix(date, self.tt.dep(trip, pos)) + live.and_then(|l| l.trip(date, trip)).map_or(0, |l| l.dep_delay_at(pos)) as i64
    }
    fn skipped(&self, trip: TripIdx, date: Date, pos: usize, live: Option<&dyn LiveView>) -> bool {
        live.and_then(|l| l.trip(date, trip)).is_some_and(|l| l.is_skipped(pos))
    }
    fn call(&self, trip: TripIdx, date: Date, pos: usize, live: Option<&dyn LiveView>) -> pb::StopCall {
        self.stop_call(trip, date, pos, live.and_then(|l| l.trip(date, trip)))
    }
    fn walk_s(&self, lw: &Leeway, a: StopIdx, b: StopIdx) -> Option<i64> {
        if a == b { Some(0) } else { lw.footpaths.get(a, b).map(|(v, f)| walk_secs(v as f32, f as f32, lw.speed).ceil() as i64) }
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

    pub fn add_leeway(&self, j: &Journey, out: &mut pb::Journey, lw: &Leeway) {
        let tt = &self.tt;
        let rides: Vec<Ride> = j
            .legs
            .iter()
            .filter_map(|l| match *l {
                Leg::Ride { trip, date, from_pos, to_pos, stay_seated, onboard, .. } => Some(Ride { trip, date, from: from_pos as usize, to: to_pos as usize, stay: stay_seated, onboard }),
                _ => None,
            })
            .collect();
        let at: Vec<usize> = out.legs.iter().enumerate().filter(|(_, l)| matches!(l.kind, Some(pb::leg::Kind::Ride(_)))).map(|(i, _)| i).collect();
        if rides.len() != at.len() || rides.is_empty() {
            return;
        }
        let stops = |r: &Ride| tt.pattern_stops(tt.trips[r.trip as usize].pattern);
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
            let ways = if !(r.onboard || in_run) { self.other_ways(lw, &rides, k, leave, base + j.arr as i64) } else { Vec::new() };
            let changes = rides.get(k + 1).filter(|x| !x.stay).map_or_else(Vec::new, |next| self.change_stops(lw, r, next, stops(r), stops(next), walks[k]));
            if let Some(pb::leg::Kind::Ride(leg)) = &mut out.legs[li].kind {
                leg.other_ways = ways;
                leg.change_stops = changes;
            }
        }
    }

    fn other_ways(&self, lw: &Leeway, rides: &[Ride], i: usize, leave: Option<(i64, i64)>, journey_arr: i64) -> Vec<pb::OtherWay> {
        let tt = &self.tt;
        let last = i + 1 == rides.len();
        let pstops = |r: &Ride| tt.pattern_stops(tt.trips[r.trip as usize].pattern);
        let prev = i.checked_sub(1).map(|k| rides[k]);
        let starts: Vec<(StopIdx, i64, i64)> = match prev {
            Some(p) => {
                let at = pstops(&p)[p.to];
                let t = self.live_arr(p.trip, p.date, p.to, lw.live) + lw.margin as i64;
                self.near(lw, at, NEAR_WALK_S).into_iter().map(|(s, w)| (s, t + w, w)).collect()
            }
            None => {
                let Some((dep, walked)) = leave else { return Vec::new() };
                lw.access.iter().filter(|&&(_, s)| (s as i64) <= walked + NEAR_WALK_S).map(|&(s, secs)| (s, dep + secs as i64, secs as i64)).collect()
            }
        };
        if starts.is_empty() {
            return Vec::new();
        }
        let (ends, by): (FxHashMap<StopIdx, i64>, i64) = if last {
            (lw.egress.iter().map(|&(s, secs)| (s, secs as i64)).collect(), journey_arr + LAST_SLACK_S)
        } else {
            let nx = rides[i + 1];
            let at = pstops(&nx)[nx.from];
            let m = lw.margin as i64;
            let to_it = self.near(lw, at, NEAR_WALK_S).into_iter().filter_map(|(s, _)| self.walk_s(lw, s, at).filter(|&w| w <= NEAR_WALK_S).map(|w| (s, w + m)));
            (to_it.collect(), self.live_dep(nx.trip, nx.date, nx.from, lw.live))
        };
        let station = |s: StopIdx| tt.stops[s as usize].station;
        let mut found: Vec<Way> = Vec::new();

        let ready: FxHashMap<StopIdx, (i64, i64)> = starts.iter().map(|&(s, t, w)| (s, (t, w))).collect();
        let first = starts.iter().map(|&(_, t, _)| t).min().unwrap_or(by);
        let ids: Vec<StopIdx> = starts.iter().map(|&(s, _, _)| s).collect();
        let base = time::to_unix(lw.date, 0);
        for ev in self.router.departures(&ids, lw.date, (first - base) as Secs, 300, lw.live) {
            let dep = base + ev.live_dep as i64;
            if dep > by {
                break;
            }
            let Some(&(ok_from, walk_to)) = ready.get(&ev.stop) else { continue };
            let (trip, pos) = (ev.trip, ev.pos as usize);
            let pat = tt.trips[trip as usize].pattern;
            let line = &tt.lines[tt.patterns[pat as usize].line as usize];
            if ev.cancelled || dep < ok_from || rides.iter().any(|y| y.trip == trip) || line.mode.bit() & lw.modes == 0 || tt.pattern_flags(pat)[pos] & FLAG_NO_PICKUP != 0 {
                continue;
            }
            let (ps, flags) = (tt.pattern_stops(pat), tt.pattern_flags(pat));
            let best = (pos + 1..ps.len())
                .filter(|&k| flags[k] & FLAG_NO_DROPOFF == 0 && !self.skipped(trip, ev.date, k, lw.live))
                .filter_map(|k| ends.get(&ps[k]).map(|&w| (self.live_arr(trip, ev.date, k, lw.live) + w, k, w)))
                .min();
            let Some((at, k, walk_from)) = best.filter(|&(at, _, _)| at <= by) else { continue };
            let badge = self.line_badge(trip);
            found.push(Way {
                at,
                dep,
                group: (0, format!("{}|{}", badge.category, badge.name), station(ps[pos]), station(ps[k])),
                out: pb::OtherWay {
                    way: Some(pb::other_way::Way::Ride(pb::OtherRide {
                        line: Some(badge),
                        headsign: tt.str(tt.trips[trip as usize].headsign).to_string(),
                        trip_id: tt.trip_gtfs_id(trip).to_string(),
                        service_date: time::fmt_date(ev.date),
                        board: Some(self.call(trip, ev.date, pos, lw.live)),
                        alight: Some(self.call(trip, ev.date, k, lw.live)),
                    })),
                    walk_s: wire::secs(walk_to + walk_from - if last { 0 } else { lw.margin as i64 }),
                    dep: wire::ts(dep),
                    arr: wire::ts(at),
                },
            });
        }

        if let (None, false, Some((leave_at, _))) = (prev, last, leave) {
            let walk = lw.access.iter().filter_map(|&(s, secs)| ends.get(&s).map(|&w| (secs as i64 + w, secs as i64, w))).min();
            if let Some((w, access, on)) = walk.filter(|&(w, _, _)| leave_at + w <= by) {
                let walk_s = access - access.min(crate::state::ACCESS_BUFFER_S as i64) + on - lw.margin as i64;
                found.push(Way {
                    at: leave_at + w,
                    dep: leave_at,
                    group: (2, String::new(), 0, 0),
                    out: pb::OtherWay { way: Some(pb::other_way::Way::Walk(pb::OtherWalk {})), walk_s: wire::secs(walk_s), dep: wire::ts(leave_at), arr: wire::ts(leave_at + w) },
                });
            }
        }
        if let Some(p) = prev {
            let (ps, flags) = (pstops(&p), tt.pattern_flags(tt.trips[p.trip as usize].pattern));
            let stay = (p.to + 1..ps.len())
                .filter(|&k| flags[k] & FLAG_NO_DROPOFF == 0 && !self.skipped(p.trip, p.date, k, lw.live))
                .filter_map(|k| ends.get(&ps[k]).map(|&w| (self.live_arr(p.trip, p.date, k, lw.live) + w, k, w)))
                .min();
            if let Some((at, k, w)) = stay.filter(|&(at, _, _)| at <= by) {
                let off = self.live_arr(p.trip, p.date, k, lw.live);
                found.push(Way {
                    at,
                    dep: off,
                    group: (1, String::new(), station(ps[k]), 0),
                    out: pb::OtherWay {
                        way: Some(pb::other_way::Way::Stay(pb::OtherStay {
                            alight: Some(self.call(p.trip, p.date, k, lw.live)),
                            line: Some(self.line_badge(p.trip)),
                            headsign: tt.str(tt.trips[p.trip as usize].headsign).to_string(),
                            trip_id: tt.trip_gtfs_id(p.trip).to_string(),
                            service_date: time::fmt_date(p.date),
                        })),
                        walk_s: wire::secs(w - if last { 0 } else { lw.margin as i64 }),
                        dep: wire::ts(off),
                        arr: wire::ts(at),
                    },
                });
            }
            let off = self.live_arr(p.trip, p.date, p.to, lw.live);
            if let Some(&w) = ends.get(&ps[p.to]) {
                let walk = w - if last { 0 } else { lw.margin as i64 };
                if walk > 0 && off + w <= by {
                    found.push(Way {
                        at: off + w,
                        dep: off,
                        group: (2, String::new(), 0, 0),
                        out: pb::OtherWay { way: Some(pb::other_way::Way::Walk(pb::OtherWalk {})), walk_s: wire::secs(walk), dep: wire::ts(off), arr: wire::ts(off + w) },
                    });
                }
            }
        }

        found.sort_by_key(|w| (w.at, w.dep));
        let mut groups: Vec<((u8, String, u32, u32), usize)> = Vec::new();
        let mut kept: Vec<pb::OtherWay> = Vec::new();
        for w in found {
            match groups.iter().position(|(g, _)| *g == w.group) {
                Some(g) if groups[g].1 >= PER_GROUP => continue,
                Some(g) => groups[g].1 += 1,
                None if groups.len() >= GROUPS => continue,
                None => groups.push((w.group, 1)),
            }
            kept.push(w.out);
        }
        kept
    }

    fn shared_stops(&self, lw: &Leeway, a: &Ride, b: &Ride, sa: &[StopIdx], sb: &[StopIdx], planned_walk: i64) -> Vec<Shared> {
        let (fa, fb) = (self.tt.pattern_flags(self.tt.trips[a.trip as usize].pattern), self.tt.pattern_flags(self.tt.trips[b.trip as usize].pattern));
        let limit = planned_walk.max(CHANGE_WALK_S);
        let mut out = Vec::new();
        for p in (if a.onboard { a.from } else { a.from + 1 })..sa.len() {
            if fa[p] & FLAG_NO_DROPOFF != 0 || self.skipped(a.trip, a.date, p, lw.live) {
                continue;
            }
            let planned = p == a.to;
            let off = self.live_arr(a.trip, a.date, p, lw.live);
            let spare = |q: usize, walk: i64| self.live_dep(b.trip, b.date, q, lw.live) - off - walk - lw.margin as i64;
            let best = if planned {
                Some(Shared { p, q: b.from, walk: planned_walk, spare: spare(b.from, planned_walk), planned })
            } else {
                (0..b.to)
                    .filter(|&q| fb[q] & FLAG_NO_PICKUP == 0 && !self.skipped(b.trip, b.date, q, lw.live))
                    .filter_map(|q| self.walk_s(lw, sa[p], sb[q]).filter(|&w| w <= limit).map(|walk| Shared { p, q, walk, spare: spare(q, walk), planned }))
                    .min_by_key(|c| (c.spare < 0, change_rank(c)))
            };
            out.extend(best);
        }
        out
    }

    fn change_stops(&self, lw: &Leeway, a: &Ride, b: &Ride, sa: &[StopIdx], sb: &[StopIdx], planned_walk: i64) -> Vec<pb::ChangeStop> {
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
            if short || o.alerts.iter().any(|a| a.kind() == pb::AlertKind::MissedConnection) { (j, shape(j)) } else { (&moved, o) }
        } else {
            (j, shape(j))
        };
        self.add_leeway(j, &mut out, lw);
        out
    }

    pub fn prefer_change_stops(&self, j: &mut Journey, lw: &Leeway) -> bool {
        let (mut moved, tt, base) = (false, &self.tt, time::to_unix(lw.date, 0));
        for i in 0..j.legs.len().saturating_sub(2) {
            let (
                Leg::Ride { trip: ta, date: da, from_pos: fa, to_pos: ta_to, stay_seated: sa_stay, onboard: oa, .. },
                Leg::Transfer { dep: wd, arr: wa, .. },
                Leg::Ride { trip: tb, date: db, from_pos: fb, to_pos: tb_to, stay_seated: false, onboard: ob, .. },
            ) = (j.legs[i], j.legs[i + 1], j.legs[i + 2])
            else {
                continue;
            };
            let a = Ride { trip: ta, date: da, from: fa as usize, to: ta_to as usize, stay: sa_stay, onboard: oa };
            let b = Ride { trip: tb, date: db, from: fb as usize, to: tb_to as usize, stay: false, onboard: ob };
            let (sa, sb) = (tt.pattern_stops(tt.trips[ta as usize].pattern), tt.pattern_stops(tt.trips[tb as usize].pattern));
            let shared = self.shared_stops(lw, &a, &b, sa, sb, (wa - wd) as i64);
            let Some(best) = shared.iter().filter(|c| c.spare >= 0).min_by_key(|c| change_rank(c)).copied() else { continue };
            if best.planned {
                continue;
            }
            let off = (self.live_arr(ta, da, best.p, lw.live) - base) as Secs;
            let (from, to) = (sa[best.p], sb[best.q]);
            let (var_m, fix_s) = if from == to { (0, 0) } else { lw.footpaths.get(from, to).unwrap_or((0, 0)) };
            if let Leg::Ride { to_pos, arr, .. } = &mut j.legs[i] {
                (*to_pos, *arr) = (best.p as u16, off);
            }
            j.legs[i + 1] = Leg::Transfer { from, to, dep: off, arr: off + best.walk as Secs, var_m, fix_s };
            if let Leg::Ride { from_pos, dep, .. } = &mut j.legs[i + 2] {
                (*from_pos, *dep) = (best.q as u16, (self.live_dep(tb, db, best.q, lw.live) - base) as Secs);
            }
            moved = true;
        }
        moved
    }

    pub fn fold_other_ways(journeys: &mut Vec<pb::Journey>) {
        let rides = |j: &pb::Journey| -> Vec<(String, String, u32, u32)> {
            j.legs
                .iter()
                .filter_map(|l| match &l.kind {
                    Some(pb::leg::Kind::Ride(r)) => Some((r.trip_id.clone(), r.service_date.clone(), r.from.as_ref()?.seq, r.to.as_ref()?.seq)),
                    _ => None,
                })
                .collect()
        };
        let all: Vec<_> = journeys.iter().map(rides).collect();
        let mut gone = vec![false; journeys.len()];
        for x in 0..journeys.len() {
            if gone[x] || all[x].is_empty() {
                continue;
            }
            let Some(pb::leg::Kind::Ride(lastx)) = journeys[x].legs.iter().rev().find_map(|l| match &l.kind {
                Some(pb::leg::Kind::Ride(_)) => l.kind.as_ref(),
                _ => None,
            }) else {
                continue;
            };
            let (ways, rx, n) = (&lastx.other_ways, &all[x], all[x].len());
            for y in 0..journeys.len() {
                if y == x || gone[y] {
                    continue;
                }
                let (jx, jy) = (&journeys[x], &journeys[y]);
                if !(jy.arr > jx.arr || (jy.arr == jx.arr && jy.transfers >= jx.transfers)) {
                    continue;
                }
                let ry = &all[y];
                let same = |k: usize| rx[k] == ry[k];
                let covered = ways.iter().any(|w| match &w.way {
                    Some(pb::other_way::Way::Ride(wr)) => {
                        ry.len() == n
                            && (0..n - 1).all(same)
                            && wr.trip_id == ry[n - 1].0
                            && wr.service_date == ry[n - 1].1
                            && wr.board.as_ref().map(|b| b.seq) == Some(ry[n - 1].2)
                            && wr.alight.as_ref().map(|a| a.seq) == Some(ry[n - 1].3)
                    }
                    Some(pb::other_way::Way::Stay(ws)) => {
                        n >= 2
                            && ry.len() == n - 1
                            && (0..n - 2).all(same)
                            && (rx[n - 2].0.as_str(), rx[n - 2].1.as_str(), rx[n - 2].2) == (ry[n - 2].0.as_str(), ry[n - 2].1.as_str(), ry[n - 2].2)
                            && ws.alight.as_ref().map(|a| a.seq) == Some(ry[n - 2].3)
                    }
                    _ => ry.len() == n - 1 && (0..n - 1).all(same),
                });
                if covered {
                    gone[y] = true;
                }
            }
        }
        let mut k = 0;
        journeys.retain(|_| {
            k += 1;
            !gone[k - 1]
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const H: Secs = 3600;
    const M: Secs = 60;

    fn j(dep: Secs, arr: Secs, transfers: u8) -> Journey {
        Journey { dep, arr, transfers, legs: vec![] }
    }
    fn main_page(picked: &[Journey]) -> (Vec<Journey>, Option<(Secs, Secs)>) {
        let best = picked.iter().min_by_key(|j| (j.arr - j.dep, j.transfers)).map(|j| (j.arr - j.dep, j.transfers)).unwrap();
        let kept: Vec<Journey> = picked.iter().filter(|j| j.transfers <= best.1 || (j.arr - j.dep) as f32 <= best.0 as f32 * 1.5 + 600.0).cloned().collect();
        let pages = kept.first().map(|f| (f.dep, kept.last().unwrap().dep));
        (kept, pages)
    }
    fn change(secs: i64, drawn: i64, climb: u32) -> wire::WalkOut {
        let pt = |name: &str| Some(pb::WalkPoint { name: name.into(), pos: Some(pb::Coord::default()), quay: None });
        wire::WalkOut {
            walk: pb::Walk { kind: pb::WalkKind::Transfer as i32, from: pt("A"), to: pt("B"), dep: 1000, arr: (1000 + secs) as u32, duration_s: secs as i32, distance_m: 300, climb_m: climb, step_free: true, ..Default::default() },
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

        let pt = |name: &str| Some(pb::WalkPoint { name: name.into(), pos: Some(pb::Coord::default()), quay: None });
        let leg = |kind: pb::WalkKind, s: Option<u32>, e: Option<u32>| wire::WalkOut {
            walk: pb::Walk { kind: kind as i32, from: pt("Home"), to: pt("Bern, Zytglogge"), approximate: s.is_none() && e.is_none(), approx_start: s, approx_end: e, ..Default::default() },
            unsure_end: true,
            drawn_s: None,
        };
        let wc = WalkProfile::step_free(1.0);
        let text = |l: wire::WalkOut| unsure_alert(&l, Some(0), &wc).unwrap().text;
        assert!(text(leg(pb::WalkKind::Access, None, Some(3))).contains("known at Bern, Zytglogge:"));
        assert!(text(leg(pb::WalkKind::Access, Some(1), None)).contains("known at Home:"));
        assert!(text(leg(pb::WalkKind::Egress, Some(1), None)).contains("known at Home:"));
        assert!(text(leg(pb::WalkKind::Direct, Some(1), Some(3))).contains("known at Home and at Bern, Zytglogge:"));
        assert!(text(leg(pb::WalkKind::Access, None, None)).contains("known at Home and at Bern, Zytglogge:"));
        assert!(unsure_alert(&leg(pb::WalkKind::Access, None, Some(3)), Some(0), &WalkProfile::normal(1.0)).is_none());
    }

    #[test]
    fn long_walk_rules_and_search() {
        let jn = |dep: Secs, arr: Secs| Journey { dep, arr, transfers: 0, legs: vec![] };
        let times = |js: &[Journey]| js.iter().map(|j| (j.dep, j.arr)).collect::<Vec<_>>();
        let got = |near: &[Journey], long: &[Journey]| times(&with_long_walks(near.to_vec(), long.to_vec()));
        let (bus, walk) = (jn(23 * H + 26 * M, 29 * H + 26 * M), jn(22 * H + 26 * M, 24 * H + 10 * M));
        assert_eq!(got(std::slice::from_ref(&bus), std::slice::from_ref(&walk)), times(&[walk.clone(), bus.clone()]));
        let before = jn(21 * H + 26 * M, 22 * H + 10 * M);
        assert_eq!(got(&[before.clone(), bus.clone()], std::slice::from_ref(&walk)), times(&[before, walk.clone(), bus.clone()]));
        let near = [jn(9 * H + 55 * M, 11 * H)];
        assert_eq!(got(&near, &[jn(10 * H + 5 * M, 10 * H + 59 * M)]), times(&near));
        assert_eq!(got(&near, &[jn(10 * H + 15 * M, 10 * H + 45 * M)]), vec![(9 * H + 55 * M, 11 * H), (10 * H + 15 * M, 10 * H + 45 * M)]);
        assert_eq!(got(&[jn(10 * H, 11 * H)], &[jn(7 * H, 10 * H + 50 * M)]), vec![(10 * H, 11 * H)]);
        assert_eq!(got(&[jn(19 * H, 20 * H)], &[jn(19 * H + 20 * M, 22 * H)]), vec![(19 * H, 20 * H)]);
        assert_eq!(got(&[], std::slice::from_ref(&walk)), times(&[walk]));

        let (far_a, far_e) = ([(8, 1500)], [(9, 1500)]);
        let jleg = |from: StopIdx, dep: Secs, to: StopIdx, arr: Secs| Journey {
            dep, arr, transfers: 0, legs: vec![Leg::Access { to: from, dep, arr: dep + 600 }, Leg::Egress { from: to, dep: arr - 600, arr }],
        };
        let asked = std::cell::RefCell::new(Vec::new());
        let run = |near: &[Journey], handicapped: &[Journey]| {
            asked.borrow_mut().clear();
            long_walk_search(&far_a, &far_e, true, true, |wide| {
                asked.borrow_mut().push(wide);
                if wide { handicapped.to_vec() } else { near.to_vec() }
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
        assert_eq!((got[0].dep, got[0].legs[0]), (9 * H + 30 * M, Leg::Access { to: 8, dep: 9 * H + 30 * M, arr: 9 * H + 10 * M }));
    }

    #[test]
    fn paging_and_rescue_behaviour() {
        let all = vec![j(22 * H + 12 * M, 30 * H + 35 * M, 3), j(30 * H + 38 * M, 34 * H + 19 * M, 1), j(31 * H, 34 * H + 50 * M, 1)];
        let (shown, pages) = page(all.clone(), true);
        assert_eq!((shown, pages), (all.clone(), main_page(&all).1));

        let all = vec![j(7 * H + 50 * M, 11 * H, 2), j(8 * H, 9 * H, 0), j(8 * H + 10 * M, 12 * H, 2), j(9 * H, 10 * H, 0)];
        assert_eq!(page(all.clone(), true), main_page(&all));
        let all = vec![j(3 * H, 6 * H + 21 * M, 2), j(5 * H, 6 * H + 21 * M, 1)];
        assert_eq!(page(all.clone(), true), main_page(&all));
        let all = vec![j(H, 6 * H, 3), j(2 * H, 6 * H, 2), j(6 * H + 30 * M, 7 * H, 0)];
        assert_eq!(page(all.clone(), true).0, vec![j(2 * H, 6 * H, 2), j(6 * H + 30 * M, 7 * H, 0)]);

        let (x, y, z) = (j(8 * H, 11 * H, 2), j(8 * H + 30, 11 * H + 30 * M, 1), j(10 * H + 30 * M, 11 * H + 45 * M, 0));
        let all = vec![x.clone(), y.clone(), z.clone()];
        let (main_shown, main_pages) = main_page(&all);
        assert_eq!(main_shown, vec![z.clone()]);
        assert_eq!(page(all.clone(), true), (vec![x.clone(), z.clone()], main_pages));
        let earlier = page(all.iter().filter(|j| j.dep <= main_pages.unwrap().0 - 60).cloned().collect(), true).0;
        assert!(earlier.contains(&x) && earlier.contains(&y));
        assert_eq!(page(all.clone(), false), main_page(&all));
        assert_eq!(page(all, false).0, vec![z]);
    }

    #[test]
    fn flatter_change_avoid_and_drawn_timing() {
        let (quick, flat) = (change(240, 240, 20), change(240, 330, 4));
        let f = flatter_way(&quick, &flat, 420, 60, 5).unwrap();
        assert_eq!((f.extra_s, f.less_climb_m), (90, 16));
        let w = retimed(flat.clone(), i64::from(quick.walk.duration_s), f);
        assert!(w.walk.duration_s == 330 && w.walk.arr == 1330 && w.walk.flatter.is_some());
        assert!(flatter_way(&quick, &flat, 389, 60, 5).is_none());
        assert!(flatter_way(&quick, &flat, 330, 0, 0).is_some());
        assert!(flatter_way(&quick, &change(240, 300, 17), 900, 60, 5).is_none());
        let mut none = flat.clone();
        none.walk.approximate = true;
        assert!(flatter_way(&quick, &none, 900, 60, 5).is_none());

        let (quick, flat) = (change(185, 185, 20), change(185, 350, 2));
        assert!(matches!(avoid_choice(&quick, &flat, 390, 30), AvoidChoice::Flatter(f) if f.extra_s == 165 && f.less_climb_m == 18));
        assert_eq!(avoid_choice(&quick, &flat, 300, 30), AvoidChoice::Quicker);
        assert_eq!(avoid_choice(&quick, &change(185, 185, 20), 300, 30), AvoidChoice::AsItIs);

        let o = as_drawn(change(120, 240, 0), 210);
        assert_eq!((o.walk.duration_s, o.walk.arr), (240, 1240));
        assert_eq!(as_drawn(change(120, 200, 0), 210).walk.duration_s, 120);
        assert_eq!(as_drawn(change(594, 554, 0), 555).walk.duration_s, 554);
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
        let d = time::from_unix(Moment::now().unix()).0;
        let (pos_a, pos_b) = (LatLon::from_deg(47.0, 7.0), LatLon::from_deg(47.2, 7.2));
        let mk_stop = |id: &str, station: StationIdx, pos: LatLon| Stop {
            gtfs_id: id.into(), sloid: String::new(), station, pos, label: "1".into(), sectors: String::new(),
            precision: Precision::Edge, compass: -1, access: QuayAccess::Unknown, modes: Mode::Rail.bit(),
        };
        let mut tt = Timetable {
            start_date: d - 1, n_days: 5,
            agencies: vec![Agency { gtfs_id: "11".into(), name: "SBB".into() }],
            lines: vec![
                Line { gtfs_route_id: "l0".into(), name: "RE 1".into(), category: "RE".into(), mode: Mode::Rail, route_type: 100, agency: 0 },
                Line { gtfs_route_id: "l1".into(), name: "IC 1".into(), category: "IC".into(), mode: Mode::Rail, route_type: 100, agency: 0 },
            ],
            stations: vec![
                Station { gtfs_id: "stA".into(), name: "A".into(), pos: pos_a, didok: 0, stops: vec![0], weight: 1, modes: Mode::Rail.bit() },
                Station { gtfs_id: "stB".into(), name: "B".into(), pos: pos_b, didok: 0, stops: vec![1], weight: 1, modes: Mode::Rail.bit() },
            ],
            stops: vec![mk_stop("sA", 0, pos_a), mk_stop("sB", 1, pos_b)],
            patterns: vec![
                Pattern { line: 0, stops_off: 0, n_stops: 2, trips_off: 0, n_trips: 1 },
                Pattern { line: 1, stops_off: 2, n_stops: 2, trips_off: 1, n_trips: 3 },
            ],
            pattern_stops: vec![0, 1, 0, 1].into(),
            pattern_flags: vec![0, 0, 0, 0].into(),
            strings: ["", "B", "1", "slow-4h", "2", "fast-later", "3", "second-later", "4", "edge-16h"].into_iter().collect(),
            service_words: 1,
            service_bits: vec![u64::MAX].into(),
            stop_pattern_off: vec![0, 2, 4].into(),
            stop_patterns: vec![(0, 0), (1, 0), (0, 1), (1, 1)],
            ..Timetable::default()
        };
        let trip = |pattern, short_name, gtfs_id| Trip { pattern, service: 0, headsign: 1, short_name, gtfs_id, sjyid: 0, headway_s: 0, flags: 0, pad: 0 };
        tt.trips = vec![trip(0, 2, 3), trip(1, 4, 5), trip(1, 6, 7), trip(1, 8, 9)].into();
        tt.set_times(&[
            7 * H + 30 * M, 7 * H + 30 * M, 12 * H + 30 * M, 12 * H + 30 * M,
            12 * H, 12 * H, 12 * H + 20 * M, 12 * H + 20 * M,
            13 * H, 13 * H, 13 * H + 30 * M, 13 * H + 30 * M,
            23 * H, 23 * H, 23 * H + 20 * M, 23 * H + 20 * M,
        ]);
        let app = App::bare(tt);
        let at = Moment::try_from(time::to_unix(d, 7 * H)).unwrap();
        let pref = |id: &str| wire::PlaceRef { id: Some(id.into()), ..Default::default() };
        let res = app.plan(&wire::PlanRequest { from: Some(pref("st:stA")), to: pref("st:stB"), onboard: None, time: Some(at), arrive_by: false, page: None, options: Default::default() }).unwrap();
        let deps: Vec<u32> = res.journeys.iter().map(|j| j.dep).collect();
        assert_eq!(deps, vec![wire::ts(time::to_unix(d, 12 * H)), wire::ts(time::to_unix(d, 13 * H)), wire::ts(time::to_unix(d, 23 * H))]);
    }

    #[test]
    fn change_stop_selection_and_other_ways_folding() {
        let shared = |p: usize, walk: i64, spare: i64| Shared { p, q: p, walk, spare, planned: false };
        let best = |c: &[Shared]| c.iter().filter(|c| c.spare >= 0).min_by_key(|c| change_rank(c)).unwrap().p;
        assert_eq!(best(&[shared(8, 60, 240), shared(9, 0, 300), shared(10, 0, 360)]), 9);
        assert_eq!(best(&[shared(8, 60, -60), shared(9, 0, 0), shared(10, 0, 60)]), 10);
        assert_eq!(best(&[shared(8, 0, 30), shared(9, 90, 200)]), 9);
        assert_eq!(best(&[shared(8, 0, 130), shared(9, 0, 600)]), 8);

        let planned = |p, q, walk| Shared { p, q, walk, spare: 66, planned: true };
        let missed = |p, q| Shared { p, q, walk: 0, spare: -60, planned: false };
        assert!(sends_change_stops(&[planned(3, 0, 0)], &[10, 11, 12, 20], &[20, 21]));
        assert!(sends_change_stops(&[planned(3, 0, 0), missed(4, 1)], &[10, 11, 12, 20, 21], &[20, 21, 22]));
        assert!(!sends_change_stops(&[planned(3, 0, 60)], &[10, 11, 12, 30], &[31, 32]));
        assert!(!sends_change_stops(&[planned(3, 0, 60), missed(4, 1)], &[10, 11, 12, 30, 32], &[31, 32, 33]));
        assert!(!sends_change_stops(&[planned(3, 0, 0)], &[10, 11, 12, 30], &[31, 32]));
        assert!(sends_change_stops(&[planned(3, 0, 60), Shared { p: 4, q: 1, walk: 0, spare: 120, planned: false }], &[10, 11, 12, 30, 32], &[31, 32, 33]));
        assert!(!sends_change_stops(&[], &[], &[]));

        let call = |seq: u32| pb::StopCall { seq, quay: Some(pb::Quay::default()), ..Default::default() };
        let ride = |trip: &str, from: u32, to: u32| pb::Leg {
            kind: Some(pb::leg::Kind::Ride(pb::RideLeg { trip_id: trip.into(), service_date: "2026-12-03".into(), from: Some(call(from)), to: Some(call(to)), ..Default::default() })),
        };
        let journey = |arr: u32, transfers: u32, legs: Vec<pb::Leg>| pb::Journey { id: format!("{arr}-{transfers}"), arr, duration_s: arr as i32, transfers, legs, ..Default::default() };
        let with_ways = |mut j: pb::Journey, ways: Vec<pb::OtherWay>| {
            if let Some(pb::leg::Kind::Ride(r)) = j.legs.iter_mut().rev().find_map(|l| l.kind.as_mut().filter(|k| matches!(k, pb::leg::Kind::Ride(_)))) {
                r.other_ways = ways;
            }
            j
        };
        let w_ride = |trip: &str, b: u32, a: u32| pb::OtherWay { way: Some(pb::other_way::Way::Ride(pb::OtherRide { trip_id: trip.into(), service_date: "2026-12-03".into(), board: Some(call(b)), alight: Some(call(a)), ..Default::default() })), ..Default::default() };
        let w_stay = |trip: &str, a: u32| pb::OtherWay { way: Some(pb::other_way::Way::Stay(pb::OtherStay { trip_id: trip.into(), service_date: "2026-12-03".into(), alight: Some(call(a)), ..Default::default() })), ..Default::default() };
        let w_walk = || pb::OtherWay { way: Some(pb::other_way::Way::Walk(pb::OtherWalk {})), ..Default::default() };

        let poly = with_ways(journey(100, 2, vec![ride("70", 0, 9), ride("7", 2, 14), ride("poly", 0, 1)]), vec![w_ride("6", 4, 5), w_stay("7", 15), w_walk()]);
        let mut js = vec![poly, journey(160, 2, vec![ride("70", 0, 9), ride("7", 2, 14), ride("6", 4, 5)]), journey(200, 1, vec![ride("70", 0, 9), ride("7", 2, 15)]), journey(220, 1, vec![ride("70", 0, 9), ride("7", 2, 14)]), journey(300, 1, vec![ride("S4", 0, 3), ride("3", 1, 8)])];
        App::fold_other_ways(&mut js);
        assert_eq!(js.iter().map(|j| j.arr).collect::<Vec<_>>(), vec![100, 300]);

        for mut pair in [
            vec![with_ways(journey(200, 1, vec![ride("70", 0, 9), ride("7", 2, 14)]), vec![w_ride("6", 2, 5)]), journey(150, 1, vec![ride("70", 0, 9), ride("6", 2, 5)])],
            vec![with_ways(journey(100, 1, vec![ride("70", 0, 9), ride("7", 2, 14)]), vec![w_ride("6", 2, 5)]), journey(160, 1, vec![ride("70", 0, 9), ride("6", 2, 6)])],
            vec![with_ways(journey(100, 1, vec![ride("70", 0, 9), ride("7", 2, 14)]), vec![w_ride("6", 2, 5)]), journey(160, 1, vec![ride("70b", 0, 9), ride("6", 2, 5)])],
        ] {
            App::fold_other_ways(&mut pair);
            assert_eq!(pair.len(), 2);
        }
    }
}
