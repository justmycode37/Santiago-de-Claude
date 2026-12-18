//! Journey planning: endpoints → access/egress walks → RAPTOR → API journeys
//! with boarding points and walking geometry.

use crate::alternatives::Leeway;
use crate::model::{self, Leg as JLeg};
use crate::moment::Moment;
use crate::state::{level_f, lonlat, App, Endpoint, Reach};
use kante_link::ends::{self, End};
use kante_core::time::{self, Date, Secs};
use kante_core::*;
use kante_raptor::{Journey, Leg, Onboard, Query};
use kante_walk::StepKind;
use rayon::prelude::*;
use rustc_hash::FxHashMap;
use std::sync::{Arc, OnceLock};
use std::time::Instant;

pub fn profile_from(o: &model::PlanOptions) -> WalkProfile {
    let stairs = match o.stairs.as_str() {
        "never" => StairsPref::Never,
        "avoid" => StairsPref::Avoid,
        _ => StairsPref::Ok,
    };
    WalkProfile {
        speed_mps: if o.walk_speed.is_finite() { o.walk_speed.clamp(0.4, 3.0) } else { DEFAULT_SPEED_MPS },
        stairs,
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

/// How a line is named in a sentence: "IC 8", "S3", "Bus 10", "Tram 9".
/// The feed's line name often already contains the category ("IC8").
pub fn line_title(l: &model::LineBadge) -> String {
    if l.name.is_empty() {
        return match l.mode {
            "cableway" => "Cableway".into(),
            "funicular" => "Funicular".into(),
            "boat" => "Boat".into(),
            "lift" => "Lift".into(),
            _ => l.category.clone(),
        };
    }
    let word = match l.mode {
        "bus" | "ondemand" => "Bus",
        "tram" => "Tram",
        "boat" => "Boat",
        "metro" => "Metro",
        _ => "",
    };
    let starts_alpha = l.name.chars().next().is_some_and(|c| c.is_alphabetic());
    if word.is_empty() || (starts_alpha && l.mode != "boat") {
        l.name.clone()
    } else {
        format!("{word} {}", l.name)
    }
}

/// The word travellers see on signs for a boarding point.
pub fn noun_word(noun: &str) -> &'static str {
    match noun {
        "track" => "platform",
        "bay" => "bay",
        "pier" => "pier",
        _ => "stop",
    }
}

fn mode_mask(o: &model::PlanOptions) -> u16 {
    match &o.modes {
        None => u16::MAX,
        Some(list) if list.is_empty() => u16::MAX,
        Some(list) => Mode::ALL.iter().filter(|m| list.iter().any(|s| s == m.as_str())).fold(0, |a, m| a | m.bit()),
    }
}

fn step_kind(k: StepKind) -> &'static str {
    match k {
        StepKind::Depart => "depart",
        StepKind::Walk => "walk",
        StepKind::Cross => "cross",
        StepKind::StairsUp => "stairs-up",
        StepKind::StairsDown => "stairs-down",
        StepKind::EscalatorUp => "escalator-up",
        StepKind::EscalatorDown => "escalator-down",
        StepKind::Lift => "lift",
        StepKind::RampUp => "ramp-up",
        StepKind::RampDown => "ramp-down",
        StepKind::Enter => "enter",
        StepKind::Exit => "exit",
        StepKind::Platform => "platform",
        StepKind::Arrive => "arrive",
    }
}

/// One end of a walk.
pub struct WalkEnd {
    pub name: String,
    pub pos: LatLon,
    pub stop: Option<StopIdx>,
    /// Its ways onto the walking network (the point itself, the doors of the building it is in).
    pub end: End,
}

/// A via's place as the walks to it and from it end (`Leg::ToVia`, `Leg::FromVia`), its station if it is one, and the
/// seconds stayed there.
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

/// Per-plan memoization of `stop_end` and drawn `walk_leg_within` calls across picked journeys.
#[derive(Default)]
struct PlanMemo {
    stops: parking_lot::Mutex<FxHashMap<StopIdx, Arc<OnceLock<WalkEnd>>>>,
    walks: parking_lot::Mutex<FxHashMap<WalkMemoKey, Arc<OnceLock<model::WalkLeg>>>>,
}

impl PlanMemo {
    fn stop_end(&self, app: &App, s: StopIdx) -> Arc<OnceLock<WalkEnd>> {
        let cell = self.stops.lock().entry(s).or_insert_with(|| Arc::new(OnceLock::new())).clone();
        cell.get_or_init(|| app.stop_end(s));
        cell
    }

    #[allow(clippy::too_many_arguments)]
    fn walk_leg_within(&self, app: &App, kind: &'static str, a: &WalkEnd, b: &WalkEnd, dep: i64, arr: i64, profile: &WalkProfile, limit: Option<f32>) -> model::WalkLeg {
        let kind_id = match kind {
            "access" => 0,
            "egress" => 1,
            "transfer" => 2,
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
        let mut leg = cell.get_or_init(|| app.walk_leg_within(kind, a, b, dep, arr, profile, limit)).clone();
        leg.dep = dep;
        leg.arr = arr;
        leg.duration_s = (arr - dep).max(0);
        if leg.approximate {
            if let Some(st) = leg.steps.first_mut() {
                st.dur_s = leg.duration_s as u32;
            }
        }
        leg
    }

    #[allow(clippy::too_many_arguments)]
    fn walk_ends(
        memo: Option<&Self>,
        app: &App,
        kind: &'static str,
        a: Result<&WalkEnd, StopIdx>,
        b: Result<&WalkEnd, StopIdx>,
        dep: i64,
        arr: i64,
        profile: &WalkProfile,
        limit: Option<f32>,
    ) -> model::WalkLeg {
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

impl App {
    fn stop_end(&self, s: StopIdx) -> WalkEnd {
        let stop = &self.tt.stops[s as usize];
        let station = &self.tt.stations[stop.station as usize];
        // A railway platform's registry point often lies on the track itself: a walk to it ends on the platform.
        let railish = Mode::Rail.bit() | Mode::Metro.bit() | Mode::RackRail.bit() | Mode::Funicular.bit();
        let end = match self.walk.as_ref() {
            Some(w) => End::stop(w, self.doors.as_ref(), stop.pos, self.link(s).map(|l| l.snap()), stop.modes & railish != 0),
            None => End::exact(stop.pos, self.link(s).map(|l| l.snap())),
        };
        WalkEnd { name: station.name.clone(), pos: stop.pos, stop: Some(s), end }
    }

    fn door_json(&self, door: u32) -> Option<model::WalkDoor> {
        let ix = self.doors.as_ref()?;
        let d = &ix.doors.doors[door as usize];
        let addr = ix.doors.addr_of(door);
        Some(model::WalkDoor {
            lat: d.pos.lat_deg(),
            lon: d.pos.lon_deg(),
            kind: ix.doors.door_kind(door).as_str(),
            addr: (!addr.is_empty()).then(|| addr.into_owned()),
            wheelchair: match ix.doors.door_wheelchair(door) {
                DOOR_WC_YES => Some("yes"),
                DOOR_WC_NO => Some("no"),
                DOOR_WC_LIMITED => Some("limited"),
                _ => None,
            },
        })
    }

    fn walk_point(&self, e: &WalkEnd) -> model::WalkPoint {
        model::WalkPoint { name: e.name.clone(), lat: e.pos.lat_deg(), lon: e.pos.lon_deg(), quay: e.stop.map(|s| self.quay(s)) }
    }

    /// Build a walk leg between two points. `dep`/`arr` are the times the
    /// router planned with; the path is recomputed here for its geometry.
    pub fn walk_leg(&self, kind: &'static str, a: &WalkEnd, b: &WalkEnd, dep: i64, arr: i64, profile: &WalkProfile) -> model::WalkLeg {
        // a walk a journey has timed (to its first stop, from its last): the candidate the stop search took for that
        // time, the cheapest of those within it (ends::reach_costs)
        let limit = matches!(kind, "access" | "egress" | "to_via" | "from_via").then_some((arr - dep).max(0) as f32);
        self.walk_leg_within(kind, a, b, dep, arr, profile, limit)
    }

    /// [`App::walk_leg`], drawn as the walk this walker prefers when it takes at most `limit` seconds, else as the
    /// quickest ([`ends::walk_within`]).
    #[allow(clippy::too_many_arguments)]
    fn walk_leg_within(&self, kind: &'static str, a: &WalkEnd, b: &WalkEnd, dep: i64, arr: i64, profile: &WalkProfile, limit: Option<f32>) -> model::WalkLeg {
        let speed = profile.speed_mps;
        let mut leg = model::WalkLeg {
            kind,
            from: self.walk_point(a),
            to: self.walk_point(b),
            dep,
            arr,
            duration_s: (arr - dep).max(0),
            distance_m: 0,
            climb_m: 0,
            descent_m: 0,
            flatter: None,
            stairs_up: 0,
            stairs_down: 0,
            lifts: 0,
            escalators: 0,
            step_free: true,
            unmapped_level_changes: 0, closed_m: 0,
            slack_s: None,
            official_min_s: None,
            approximate: false,
            geometry: vec![],
            levels: vec![],
            steps: vec![],
            door: None,
            start_door: None,
            covered: vec![],
            approx_start: None,
            approx_end: None,
            network: None,
            no_step_free_door: false,
            unsure_end: false,
            drawn_s: None,
        };
        if a.stop.is_some() && a.stop == b.stop {
            leg.geometry = vec![lonlat(&a.pos), lonlat(&a.pos)];
            leg.levels = vec![None, None];
            return leg;
        }
        let walk = self.walk.as_ref().and_then(|w| ends::walk_within(w, &a.end, &b.end, profile, limit));
        match walk {
            Some(w) => {
                // from the point into the building's door and out of it, or straight onto the network; the path; on
                // to the door or the point at the other end (see kante_link::ends)
                let d = ends::draw(self.doors.as_ref(), &a.end, &b.end, &w);
                let p = &w.path;
                let shift = d.head;
                leg.geometry = d.geometry.iter().map(lonlat).collect();
                leg.levels = d.levels.iter().map(|l| level_f(*l)).collect();
                leg.approx_start = d.approx_start;
                leg.approx_end = d.approx_end;
                leg.network = Some([d.head, d.path_end]);
                leg.door = w.to.door.and_then(|o| self.door_json(o));
                leg.start_door = w.from.door.and_then(|o| self.door_json(o));
                leg.no_step_free_door = b.end.no_step_free_door;
                leg.unsure_end = w.from.unsure || w.to.unsure;
                leg.drawn_s = Some(w.secs.ceil() as i64);
                leg.covered = p.covered.iter().map(|&(v0, v1, c)| model::WalkCovered { kind: c.as_str(), from: v0 + shift, to: v1 + shift }).collect();
                let last_vertex = leg.geometry.len().saturating_sub(1) as u32;
                let n_steps = p.steps.len();
                leg.steps = p
                    .steps
                    .iter()
                    .enumerate()
                    .map(|(i, s)| model::WalkStep {
                        kind: step_kind(s.kind),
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
                // Say where the walk ends in the traveller's terms.
                if let (Some(last), Some(q)) = (leg.steps.last_mut(), leg.to.quay.as_ref()) {
                    if last.kind == "arrive" {
                        let mut text = match (q.noun, q.label.is_empty()) {
                            (_, true) | ("stop", _) | ("edge", _) => format!("Arrive at the stop {}", q.station_name),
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
                    if last.kind == "arrive" {
                        last.text = match (&d.addr, d.kind) {
                            (Some(a), _) => format!("Arrive at the entrance, {a}"),
                            (None, "main") => "Arrive at the main entrance".to_string(),
                            _ => "Arrive at the entrance".to_string(),
                        };
                    }
                }
                leg.distance_m = w.dist_m.round() as u32;
                leg.climb_m = p.climb_m.round() as u32;
                leg.descent_m = p.descent_m.round() as u32;
                leg.stairs_up = p.stairs_up;
                leg.stairs_down = p.stairs_down;
                leg.lifts = p.lifts;
                leg.escalators = p.escalators;
                leg.unmapped_level_changes = p.unmapped_level_changes;
                leg.closed_m = p.closed_m.round() as u32;
                leg.step_free = d.step_free;
                if kind == "direct" {
                    let secs = w.secs.ceil() as i64;
                    leg.duration_s = secs;
                    leg.arr = dep + secs;
                }
            }
            None => {
                let d = a.pos.dist_m(&b.pos);
                leg.approximate = true;
                leg.step_free = false;
                leg.distance_m = (d * 1.35).round() as u32;
                leg.geometry = vec![lonlat(&a.pos), lonlat(&b.pos)];
                leg.levels = vec![None, None];
                if kind == "direct" {
                    let secs = (d * 1.35 / speed).ceil() as i64;
                    leg.duration_s = secs;
                    leg.arr = dep + secs;
                }
                leg.steps = vec![model::WalkStep {
                    kind: "walk",
                    text: format!("Walk about {} m to {}", leg.distance_m, b.name),
                    dist_m: leg.distance_m,
                    dur_s: leg.duration_s as u32,
                    name: None,
                    level: None,
                    to_level: None,
                    from: 0,
                    to: 1,
                }];
            }
        }
        // Where a walk leg is finished for output (journeys of every kind, the walk-only answer, PlanWalk): a leg
        // with a guessed end, or no path at all, is never step-free, and a step-free walker's journey says so
        // (unsure_alert)
        if leg.approx_start.is_some() || leg.approx_end.is_some() || leg.approximate {
            leg.step_free = false;
            leg.unsure_end = true;
        }
        leg
    }

    pub fn stop_call(&self, trip: TripIdx, date: Date, pos: usize, live: Option<&TripLive>) -> model::StopCall {
        let tt = &self.tt;
        let pat = tt.trips[trip as usize].pattern;
        let stops = tt.pattern_stops(pat);
        let flags = tt.pattern_flags(pat)[pos];
        let planned = stops[pos];
        let actual = live.map(|l| l.quay_at(pos)).filter(|&q| q != NONE && q != planned);
        let n = stops.len();
        model::StopCall {
            seq: pos as u16,
            quay: self.quay(actual.unwrap_or(planned)),
            arr: (pos > 0).then(|| time::to_unix(date, tt.arr(trip, pos))),
            dep: (pos + 1 < n).then(|| time::to_unix(date, tt.dep(trip, pos))),
            // only where the time is live: before the feed's first report it is the timetable's
            arr_delay_s: live.filter(|l| pos > 0 && l.is_live_at(pos)).map(|l| l.arr_delay_at(pos)),
            dep_delay_s: live.filter(|l| pos + 1 < n && l.is_live_at(pos)).map(|l| l.dep_delay_at(pos)),
            planned_label: actual.map(|_| tt.stops[planned as usize].label.clone()),
            skipped: live.map(|l| l.is_skipped(pos)).unwrap_or(false),
            on_request: flags & (FLAG_PICKUP_ON_REQUEST | FLAG_DROPOFF_ON_REQUEST) != 0,
            live: live.is_some_and(|l| l.is_live_at(pos)),
            occupancy: self.occupancy_at(trip, date, pos),
        }
    }

    pub fn live_state(live: Option<&TripLive>) -> &'static str {
        match live {
            Some(l) if l.observed_pos >= 0 => "observed",
            Some(_) => "predicted",
            None => "timetable",
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn ride_leg(&self, trip: TripIdx, date: Date, from_pos: usize, to_pos: usize, stay: bool, onboard: bool, live: Option<&dyn LiveView>) -> model::RideLeg {
        let tt = &self.tt;
        let t = &tt.trips[trip as usize];
        let tl = live.and_then(|l| l.trip(date, trip));
        let stops = tt.pattern_stops(t.pattern);
        let calls: Vec<model::StopCall> = (from_pos..=to_pos).map(|p| self.stop_call(trip, date, p, tl)).collect();
        let geometry = calls.iter().map(|c| [c.quay.lon, c.quay.lat]).collect();
        let (path, path_at, straight_hops) = if self.shapes.is_some() {
            let run = crate::liveapi::Run::of_trip(self, trip, date, tl);
            crate::liveapi::run_path(self, &run, from_pos, to_pos).unwrap_or_default()
        } else {
            Default::default()
        };
        let (towards, bearing) = if from_pos + 1 < stops.len() {
            let a = &tt.stops[stops[from_pos] as usize];
            let b = &tt.stops[stops[from_pos + 1] as usize];
            (Some(tt.stations[b.station as usize].name.clone()), Some(a.pos.bearing_deg(&b.pos).round()))
        } else {
            (None, None)
        };
        let number = tt.str(t.short_name);
        let mut it = calls.into_iter();
        let first = it.next().expect("ride has a first call");
        let mut rest: Vec<model::StopCall> = it.collect();
        let last = rest.pop().unwrap_or_else(|| first.clone());
        model::RideLeg {
            line: self.line_badge(trip),
            headsign: tt.str(t.headsign).to_string(),
            number: (!number.is_empty()).then(|| number.to_string()),
            trip_id: tt.trip_gtfs_id(trip).to_string(),
            service_date: time::fmt_date(date),
            from: first,
            to: last,
            intermediate: rest,
            geometry,
            path,
            path_at,
            straight_hops,
            stay_on_board: stay,
            onboard,
            headway_s: (t.flags & TRIP_FREQUENCY != 0).then_some(t.headway_s),
            cancelled: tl.map(|l| l.cancelled).unwrap_or(false),
            live: Self::live_state(tl),
            towards,
            bearing,
            other_ways: Vec::new(),
            change_stops: Vec::new(),
            bikes: (t.flags & TRIP_BIKES) >> TRIP_BIKES_SHIFT,
        }
    }

    /// Convert one router journey into the API shape.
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
        vias: &[ViaEnd],
    ) -> model::Journey {
        let tt = &self.tt;
        let ux = |s: Secs| time::to_unix(date, s);
        let walk_leg = |kind: &'static str, a: Result<&WalkEnd, StopIdx>, b: Result<&WalkEnd, StopIdx>, dep: i64, arr: i64| {
            let limit = matches!(kind, "access" | "egress" | "to_via" | "from_via").then_some((arr - dep).max(0) as f32);
            PlanMemo::walk_ends(memo, self, kind, a, b, dep, arr, profile, limit)
        };
        let mut legs: Vec<JLeg> = Vec::with_capacity(j.legs.len());
        // the stops of each change (by its index in `legs`) and the stays at vias in it, to walk it another way below
        let mut changes: Vec<(usize, StopIdx, StopIdx, i64)> = Vec::new();
        let mut alerts: Vec<model::JourneyAlert> = Vec::new();
        // when the via walked to last was reached, as shown
        let mut place_at: Option<i64> = None;
        // the walks to a via's place, and the access walk to a via's station (by their index in `legs`), and the time
        // after them that is not theirs to spare: the stays
        let mut via_stays: Vec<(usize, i64)> = Vec::new();
        let mut key: u64 = 1469598103934665603;
        let mut mix = |v: u64| {
            key = (key ^ v).wrapping_mul(1099511628211);
        };

        for (li, leg) in j.legs.iter().enumerate() {
            match *leg {
                Leg::Access { to: s, dep, arr } => {
                    let at_station = from_is_station == Some(tt.stops[s as usize].station);
                    if at_station && arr - dep <= 0 {
                        continue; // already at the station: nothing to walk
                    }
                    // The buffer is waiting at the stop, not walking.
                    let buf = (crate::state::ACCESS_BUFFER_S as i64).min((arr - dep) as i64);
                    if arr - dep > longest_walk {
                        alerts.push(long_walk_alert(legs.len(), &format!("to {}", tt.stations[tt.stops[s as usize].station as usize].name), longest_walk));
                    }
                    let mut w = walk_leg("access", Ok(from), Err(s), ux(dep), ux(arr) - buf);
                    // timed by the walk drawn (the stop search timed the cheapest way of all the candidates, the walk
                    // drawn may take another): a longer one takes the wait at the stop, and starts earlier only beyond it
                    if let Some(s) = w.drawn_s {
                        let board = ux(arr);
                        w.duration_s = s;
                        w.arr = (w.dep + s).min(board);
                        w.dep = w.arr - s;
                    }
                    // boarded after the stays at the vias the stop is at (the router's access ends that much before
                    // the ride): they are no slack
                    // (none without vias: no list kept then)
                    if let Some(&Leg::Ride { dep: next, .. }) = j.legs.get(li + 1).filter(|_| !vias.is_empty()) {
                        via_stays.push((legs.len(), (next - arr).max(0) as i64));
                    }
                    legs.push(JLeg::Walk(w));
                }
                Leg::Egress { from: s, dep, arr } => {
                    let at_station = to_is_station == Some(tt.stops[s as usize].station);
                    if at_station && arr - dep <= 0 {
                        continue;
                    }
                    let buf = (crate::state::ACCESS_BUFFER_S as i64).min((arr - dep) as i64);
                    if arr - dep > longest_walk {
                        alerts.push(long_walk_alert(legs.len(), &format!("from {}", tt.stations[tt.stops[s as usize].station as usize].name), longest_walk));
                    }
                    let mut w = walk_leg("egress", Err(s), Ok(to), ux(dep), ux(arr) - buf);
                    // timed by the walk drawn, in travel order (the stop search ran from the destination)
                    if let Some(s) = w.drawn_s {
                        w.duration_s = s;
                        w.arr = w.dep + s;
                    }
                    legs.push(JLeg::Walk(w));
                }
                // A via's place: walked to from the stop the ride ends at (none when that is the via's station) or from
                // the start, and on from it to the next ride's stop (also one of its station's: where the stay ends)
                // or to the destination. Each timed by the walk drawn, in travel order; the walk on reaches the stop
                // when the router has it there.
                Leg::ToVia { via, from: s, dep, arr } => {
                    let v = &vias[via as usize];
                    if s != NONE && v.station == Some(tt.stops[s as usize].station) && arr - dep <= 0 {
                        place_at = Some(ux(arr));
                        continue;
                    }
                    let mut w = match s {
                        NONE => walk_leg("to_via", Ok(from), Ok(&v.to), ux(dep), ux(arr)),
                        _ => walk_leg("to_via", Err(s), Ok(&v.to), ux(dep), ux(arr) - (crate::state::ACCESS_BUFFER_S as i64).min((arr - dep) as i64)),
                    };
                    if let Some(d) = w.drawn_s {
                        w.duration_s = d;
                        // from the start: there when the router has it there, as from a stop: off the ride, on foot
                        if s == NONE {
                            w.dep = w.arr - d;
                        } else {
                            w.arr = w.dep + d;
                        }
                    }
                    // (straight from the start: the walk drawn, there is no stop's buffer in it)
                    let long = if s == NONE { w.duration_s } else { (arr - dep) as i64 };
                    if long > longest_walk as i64 {
                        alerts.push(long_walk_alert(legs.len(), &format!("to {}", v.to.name), longest_walk));
                    }
                    place_at = Some(w.arr);
                    legs.push(JLeg::Walk(w));
                }
                Leg::FromVia { via, to: s, dep, arr } => {
                    let v = &vias[via as usize];
                    // The router's time from the stop walked to (`arr`) to the ride: the change margin after a ride,
                    // then the stays at the vias after this one at that stop's station (boarded in a later layer).
                    let next = match j.legs.get(li + 1) {
                        Some(&Leg::Ride { dep, .. }) => dep,
                        _ => arr,
                    };
                    let m = if legs.iter().any(|l| matches!(l, JLeg::Ride(_))) { margin } else { 0 };
                    let later = if s == NONE { 0 } else { (next - arr - m).max(0) as i64 };
                    // (to its station's own stop: there already, as a walk to it from one is)
                    if s != NONE && v.station == Some(tt.stops[s as usize].station) && arr - dep <= 0 {
                        // the walk there straight on to the ride: the stays and the margin are no slack
                        if matches!(legs.last(), Some(JLeg::Walk(w)) if w.kind == "to_via") {
                            via_stays.push((legs.len() - 1, v.stay + (next - arr) as i64));
                        }
                        // The walk there drawn longer than the router timed it, past the margin, cuts the stays: the
                        // walk on is drawn after them, and the journey left out when it then misses its ride (below).
                        match place_at {
                            Some(t) if t + v.stay + later > ux(next) => {}
                            _ => {
                                place_at = None;
                                continue;
                            }
                        }
                    }
                    let mut w = match s {
                        NONE => walk_leg("from_via", Ok(&v.from), Ok(to), ux(dep), ux(arr)),
                        _ => walk_leg("from_via", Ok(&v.from), Err(s), ux(dep), ux(arr) - (crate::state::ACCESS_BUFFER_S as i64).min((arr - dep) as i64)),
                    };
                    if let Some(d) = w.drawn_s {
                        w.duration_s = d;
                        // to a stop: there when the router has it there at the latest, leaving later if it can
                        w.arr = if s == NONE { w.dep + d } else { (w.dep + d).min(ux(arr)) };
                        w.dep = w.arr - d;
                    }
                    // Never before the stay is over (the walk there may be drawn longer than the router timed it): a
                    // journey that then misses its ride is left out (`keep_forward`), the stay is not cut short.
                    if let Some(t) = place_at.take().map(|t| t + v.stay).filter(|&t| w.dep < t) {
                        (w.dep, w.arr) = (t, t + w.duration_s);
                    }
                    if s != NONE {
                        // nor the stays at the station after the walk: a journey left with too little time for them
                        // before its ride is no journey (shown after them, past the ride, for `keep_forward`)
                        if w.arr + later > ux(next) {
                            (w.dep, w.arr) = (w.dep + later, w.arr + later);
                        }
                        // and they are no slack
                        via_stays.push((legs.len(), later));
                    }
                    let long = if s == NONE { w.duration_s } else { (arr - dep) as i64 };
                    if long > longest_walk as i64 {
                        alerts.push(long_walk_alert(legs.len(), &format!("from {}", v.from.name), longest_walk));
                    }
                    legs.push(JLeg::Walk(w));
                }
                Leg::Transfer { from: a, to: b, dep, arr, stay, .. } => {
                    let mut w = walk_leg("transfer", Err(a), Err(b), ux(dep), ux(arr));
                    w.official_min_s = tt.official_transfer(a, b);
                    changes.push((legs.len(), a, b, stay as i64));
                    legs.push(JLeg::Walk(w));
                }
                Leg::Ride { trip, date: d, from_pos, to_pos, stay_seated, onboard, .. } => {
                    mix(trip as u64);
                    mix(((d as u64) << 32) | ((from_pos as u64) << 16) | to_pos as u64);
                    legs.push(JLeg::Ride(self.ride_leg(trip, d, from_pos as usize, to_pos as usize, stay_seated, onboard, live)));
                }
            }
        }

        // Slack on walks that lead to a departure, and alerts.
        // (a time a ride leg has not got is none, never the 1970 epoch)
        let live_dep = |r: &model::RideLeg| r.from.dep.map(|t| t + r.from.dep_delay_s.unwrap_or(0) as i64);
        let live_arr = |r: &model::RideLeg| r.to.arr.map(|t| t + r.to.arr_delay_s.unwrap_or(0) as i64);
        for i in 0..legs.len() {
            let next_dep = match legs.get(i + 1) {
                Some(JLeg::Ride(r)) => live_dep(r),
                _ => None,
            };
            let prev_arr = match i.checked_sub(1).and_then(|p| legs.get(p)) {
                Some(JLeg::Ride(r)) => live_arr(r),
                _ => None,
            };
            let change = changes.iter().find(|c| c.0 == i);
            // (a stay at a via is no time to walk, nor to spare)
            let stay = change.map_or(0, |c| c.3);
            // (the walk on from a via's place is a change's when a ride came before: the stay is before it)
            let rode = legs[..i].iter().any(|l| matches!(l, JLeg::Ride(_)));
            if let (Some(nd), Some(&(_, a, b, _))) = (next_dep, change) {
                if let JLeg::Walk(w) = &mut legs[i] {
                    let room = nd - prev_arr.unwrap_or(w.dep) - margin as i64 - stay;
                    if let Some(other) = self.change_walk(w, a, b, room, margin as i64, profile, flatter, false, memo) {
                        *w = other;
                    }
                }
            }
            if let JLeg::Walk(w) = &mut legs[i] {
                // a step-free walker's walk (any of them) with a guessed end: said here
                alerts.extend(unsure_alert(w, Some(i), profile));
                if let Some(nd) = next_dep {
                    let from_via = w.kind == "from_via";
                    let start = if from_via { w.dep } else { prev_arr.unwrap_or(w.dep) };
                    let m = if w.kind == "transfer" || (from_via && rode) { margin as i64 } else { 0 };
                    let after = via_stays.iter().find(|v| v.0 == i).map_or(0, |v| v.1);
                    let slack = nd - start - w.duration_s - m - stay - after;
                    w.slack_s = Some(slack);
                    if w.kind == "transfer" {
                        let spare = nd - start - w.duration_s - stay;
                        if spare < 0 {
                            alerts.push(model::JourneyAlert { severity: "severe", kind: "missed-connection", leg: Some(i), text: format!("You will miss this change at {} with the current delays", w.to.name) });
                        } else if spare < TIGHT_S {
                            alerts.push(model::JourneyAlert { severity: "warning", kind: "tight-change", leg: Some(i), text: format!("Tight change at {}: {} s to spare after walking", w.to.name, spare) });
                        } else if let Some(off) = w.official_min_s {
                            if nd - start - stay < off as i64 {
                                alerts.push(model::JourneyAlert {
                                    severity: "info",
                                    kind: "tight-change",
                                    leg: Some(i),
                                    text: format!("Change at {} is shorter than the official minimum ({} min)", w.to.name, (off as f32 / 60.0).ceil() as u32),
                                });
                            }
                        }
                        if w.approximate {
                            alerts.push(model::JourneyAlert { severity: "info", kind: "other", leg: Some(i), text: format!("Walking time for the change at {} is estimated (path not mapped)", w.to.name) });
                        }
                    }
                }
            }
            if let JLeg::Ride(r) = &legs[i] {
                if r.cancelled {
                    alerts.push(model::JourneyAlert { severity: "severe", kind: "cancelled", leg: Some(i), text: format!("{} to {} is cancelled", line_title(&r.line), r.headsign) });
                } else if r.from.dep_delay_s.unwrap_or(0) >= 180 {
                    alerts.push(model::JourneyAlert {
                        severity: "info",
                        kind: "delay",
                        leg: Some(i),
                        text: format!("{} is about {} min late", line_title(&r.line), (r.from.dep_delay_s.unwrap_or(0) as f32 / 60.0).round() as i32),
                    });
                }
                if r.from.planned_label.is_some() {
                    alerts.push(model::JourneyAlert {
                        severity: "warning",
                        kind: "platform-change",
                        leg: Some(i),
                        text: {
                            let word = noun_word(r.from.quay.noun);
                            let mut cap = word.to_string();
                            cap[..1].make_ascii_uppercase();
                            match r.from.planned_label.as_deref().filter(|p| !p.is_empty()) {
                                Some(was) => format!("{cap} changed at {}: now {} {} (was {})", r.from.quay.station_name, word, r.from.quay.label, was),
                                None => format!("{cap} at {}: now {} {}", r.from.quay.station_name, word, r.from.quay.label),
                            }
                        },
                    });
                }
            }
        }

        let (mut walk_s, mut walk_m) = (0i64, 0u32);
        for l in &legs {
            if let JLeg::Walk(w) = l {
                walk_s += w.duration_s;
                walk_m += w.distance_m;
            }
        }
        // Journey bounds follow the legs that are actually shown.
        let dep = match legs.first() {
            Some(JLeg::Walk(w)) => w.dep,
            Some(JLeg::Ride(r)) if r.onboard => ux(j.dep),
            Some(JLeg::Ride(r)) => live_dep(r).unwrap_or(ux(j.dep)),
            None => ux(j.dep),
        };
        let arr = match legs.last() {
            Some(JLeg::Walk(w)) => w.arr,
            Some(JLeg::Ride(r)) => live_arr(r).unwrap_or(ux(j.arr)),
            None => ux(j.arr),
        };
        model::Journey { id: format!("{dep}-{arr}-{key:x}"), dep, arr, duration_s: arr - dep, transfers: j.transfers, walk_s, walk_m, legs, alerts }
    }

    /// A change walked another way than the router timed it with, given `room` seconds for the walk (the time from
    /// arriving to leaving, less the walker's margin). The footpaths time a change as a walker who minds hills a
    /// little walks it (`HillsPref::Normal`); a flatter way is timed as that plus the seconds it takes longer:
    ///
    /// - a walker who avoids hills (`w`, the way such a walker routes) walks it when it fits in the room, and
    ///   otherwise the quicker way the footpaths timed;
    /// - one who minds them a little, with `flatter` on, walks the way a walker who avoids them takes when it climbs
    ///   at least 5 m less and still leaves a minute in hand.
    ///
    /// Neither leaves a change tight (under [`TIGHT_S`] to spare, `margin` included) for a flatter way. Every walk of
    /// a change is drawn within `room` (as the walker prefers when that fits, else the quickest): the footpaths time
    /// the quickest walk when the preferred one is over their bound, and the walk drawn must be one that makes it.
    /// [`model::WalkLeg::flatter`] says by how much the walk is longer and climbs less. `own_time`: there is no
    /// footpath's time (PlanWalk asked for a change again): every walk is timed as drawn. `None`: walk it as it is.
    #[allow(clippy::too_many_arguments)]
    fn change_walk(&self, w: &model::WalkLeg, a: StopIdx, b: StopIdx, room: i64, margin: i64, profile: &WalkProfile, flatter: bool, own_time: bool, memo: Option<&PlanMemo>) -> Option<model::WalkLeg> {
        if w.approximate || w.drawn_s.is_none() || self.walk.is_none() {
            return None;
        }
        let walk = |hills: HillsPref, limit: Option<f32>| {
            let mut o = PlanMemo::walk_ends(memo, self, "transfer", Err(a), Err(b), w.dep, w.arr, &WalkProfile { hills, ..*profile }, limit);
            o.official_min_s = w.official_min_s;
            // no footpath's time (a change asked again): each walk timed as drawn
            if let (true, Some(d)) = (own_time, o.drawn_s) {
                o.duration_s = d;
                o.arr = o.dep + d;
            }
            o
        };
        let routed = |o: &model::WalkLeg| !o.approximate && o.drawn_s.is_some();
        // within the time there is: the way asked for when it fits, else the quickest (ends::walk_within)
        let limit = Some(room.max(0) as f32);
        // a walk drawn longer than the time there is, and than the footpath's time (which times the quickest walk when
        // the preferred one is over its bound): drawn again within the time. Even the quickest longer than the time
        // there is: timed as drawn, so that the change says it is missed; not where the timetable gives a minimum
        // change time (the walk is drawn between the platforms' registry points, which can lie far apart, and that
        // time is what people walk)
        let fit = |hills: HillsPref| Some(walk(hills, limit)).filter(routed).map(|o| as_drawn(o, room));
        // too long: timed longer than the room (a quicker way may still make it), or drawn longer than it and than
        // it is timed (with no footpath's time, drawn longer than the room)
        let too_long = |o: &model::WalkLeg| o.duration_s > room || o.drawn_s.is_some_and(|d| d > room && (own_time || d > o.duration_s));
        // seconds the flatter way must leave beyond the margin, so that the change is not tight
        let untight = (TIGHT_S - margin).max(0);
        match profile.hills {
            HillsPref::Avoid => {
                // `w` is the flatter way; the quicker one is the way a walker minding hills a little takes, within
                // the time there is (the quickest when even that is too long)
                let quick = walk(HillsPref::Normal, limit);
                if !routed(&quick) {
                    return if too_long(w) { fit(HillsPref::Avoid) } else { None };
                }
                match avoid_choice(&quick, w, room, untight) {
                    AvoidChoice::Flatter(f) => Some(retimed(w.clone(), quick.duration_s, f)),
                    AvoidChoice::AsItIs => None,
                    AvoidChoice::Quicker => Some(as_drawn(quick, room)),
                }
            }
            hills => {
                let fitted = if too_long(w) { fit(hills) } else { None };
                let base = fitted.as_ref().unwrap_or(w);
                if hills == HillsPref::Normal && flatter && base.climb_m >= 5 {
                    // the way a walker avoiding hills takes, as it is (not the quickest in its place): flatter_way
                    // says whether it fits
                    let flat = walk(HillsPref::Avoid, None);
                    if let Some(f) = flatter_way(base, &flat, room, untight.max(60), 5) {
                        return Some(retimed(flat, base.duration_s, f));
                    }
                }
                fitted
            }
        }
    }

    /// Range search over `[from, from + total]`, split into `chunks` windows
    /// that run in parallel. Each window's answer is Pareto-optimal only
    /// within itself, so the union is filtered again: an option is dropped
    /// when another leaves no earlier, arrives no later and needs no more
    /// changes.
    fn range(&self, base: &Query, from: Secs, total: Secs, chunks: i32) -> Vec<Journey> {
        // A search through vias holds a set of labels per via and one more: as many times fewer windows at once, so
        // that a plan holds no more working memory than one without vias (what `plan_slots` is set for).
        let chunks = (chunks / (base.via.len().min(kante_raptor::MAX_VIA) as i32 + 1)).max(1);
        let step = total / chunks;
        let all: Vec<Journey> = (0..chunks)
            .into_par_iter()
            .flat_map_iter(|k| {
                // Windows are closed on both ends; start each one a second
                // after the previous one ended.
                let start = from + k * step + (k > 0) as i32;
                let end = if k + 1 == chunks { from + total } else { from + (k + 1) * step };
                let q = Query { from: start, window: end - start, ..*base };
                self.router.plan(&q)
            })
            .collect();
        pareto_merge(all)
    }

    /// Seconds on foot from `a` to `b` as a journey's walk between them is drawn (the straight line where there is no
    /// walking network), if within `max_s`.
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

    fn direct_walk(&self, from: &WalkEnd, to: &WalkEnd, start: i64, profile: &WalkProfile) -> Option<model::Journey> {
        let crow = from.pos.dist_m(&to.pos);
        if crow > 3500.0 || crow < 1.0 {
            return None;
        }
        let w = self.walk_leg("direct", from, to, start, start, profile);
        if w.duration_s > 50 * 60 {
            return None;
        }
        Some(model::Journey {
            id: format!("walk-{}-{}", w.dep, w.arr),
            dep: w.dep,
            arr: w.arr,
            duration_s: w.duration_s,
            transfers: 0,
            walk_s: w.duration_s,
            walk_m: w.distance_m,
            alerts: unsure_alert(&w, Some(0), profile).into_iter().collect(),
            legs: vec![JLeg::Walk(w)],
        })
    }

    /// The journeys asked for.
    ///
    /// The traveller's longest walk gives way to a journey that is far better: the stops up to twice as far are
    /// searched too, and a journey that walks to or from one is offered beside the others where it gets there
    /// [`LONG_WALK_SAVES`] sooner than those that keep to the longest walk, or leaves that much later, or the two
    /// together: a walk of 21 minutes at midnight instead of the first bus at five ([`with_long_walks`]). It says so
    /// (the `long-walk` alert). The journeys within the longest walk are all still there. Not for a step-free
    /// walker or one in a wheelchair, and not when asked to arrive by a time.
    ///
    /// Where even that leaves no journey — no stop, or only stops nothing calls at these days (a cable car closed
    /// between the seasons) — the stops within twice the longest walk are taken as if within it, then those within
    /// an hour: a hut twenty-five minutes from the nearest bus is still somewhere people go, and a journey with a
    /// long walk says more than no journey at all.
    pub fn plan(&self, req: &model::PlanRequest) -> Result<model::PlanResponse, String> {
        const FARTHEST: Secs = 60 * 60;
        let nothing = |r: &Result<model::PlanResponse, String>| match r {
            Ok(p) => p.journeys.is_empty(),
            Err(e) => e == NO_STOP,
        };
        let asked = longest_walk(&req.options);
        let first = self.plan_within(req, asked);
        if !nothing(&first) {
            return first;
        }
        // (what the first search looked at: with the far stops, twice the longest walk already)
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

    /// The stops within `reach` seconds' walk of `ep` (the traveller's longest walk, [`App::reach`]), and those
    /// beyond it within `far` seconds, with the seconds the walk takes (none when `far` is no farther). Both share
    /// one doubt-0 walk pass up to `far` on cache miss.
    fn reach_and_beyond(&self, ep: &Endpoint, profile: &WalkProfile, reach: Secs, far: Secs, to_here: bool) -> (Arc<Reach>, Vec<(StopIdx, Secs)>) {
        if far <= reach {
            return (self.reach(ep, profile, reach, to_here), Vec::new());
        }
        let (near, wide) = self.reach_pair(ep, profile, reach, far, to_here);
        // (`near.stops` is sorted by stop)
        let beyond = wide.stops.iter().copied().filter(|&(s, _)| near.stops.binary_search_by_key(&s, |&(n, _)| n).is_err()).collect();
        (near, beyond)
    }

    /// Does anything call at one of these stops on `days`, those a plan's searches can reach?
    fn served(&self, stops: &[(StopIdx, Secs)], days: &std::ops::RangeInclusive<Date>) -> bool {
        let tt = &self.tt;
        stops.iter().any(|&(s, _)| {
            tt.stop_patterns(s).iter().any(|&(p, _)| {
                let pat = &tt.patterns[p as usize];
                (pat.trips_off..pat.trips_off + pat.n_trips).any(|t| days.clone().any(|d| tt.trip_active(t, d)))
            })
        })
    }

    /// [`App::plan`] with the stops within `reach` seconds' walk of the two ends.
    fn plan_within(&self, req: &model::PlanRequest, reach: Secs) -> Result<model::PlanResponse, String> {
        let t0 = Instant::now();
        let tt = &self.tt;
        let opt = &req.options;
        let now = Moment::now();
        // the time asked for (of the page asked for)
        let asked = match req.page {
            Some(Page::Later(t) | Page::Earlier(t)) => t,
            None => req.time.unwrap_or(now),
        };
        // every walk of the plan, in the stop searches and as drawn, avoids ways closed at the time asked: one time
        // for all, so that a walk is drawn the way the stop search timed it
        let profile = WalkProfile { at: Some(asked.walk_time()), ..profile_from(opt) };
        let margin = opt.transfer_margin_s.clamp(0, 1800);
        let max_walk = longest_walk(opt);
        let live_arc = self.live_view();
        let live: Option<&dyn LiveView> = live_arc.as_deref();

        // the stops beyond the longest walk, up to twice as far, for a journey that is far better (see `plan`); not
        // beyond a walk that is already longer than the traveller's, taken because there was nothing within it
        let far = far_reach(req.arrive_by, &profile, reach, max_walk);
        // the places to go through: any place, or a station by its id (older clients)
        let via_ep = req
            .via
            .iter()
            .map(|v| match &v.place {
                Some(p) => self.resolve(p),
                None => self.resolve(&model::PlaceRef { id: Some(v.station.clone()), ..Default::default() }),
            })
            .collect::<Result<Vec<_>, _>>()?;
        let to_ep = self.resolve(&req.to)?;
        // door to door: the stops near the start are searched at the same time as those near the end (an error of the
        // start's is still told after one of the end's)
        let from_ep: Option<Result<Endpoint, String>> = match req.onboard {
            Some(_) => None,
            None => Some(req.from.as_ref().ok_or_else(|| "from is required".to_string()).and_then(|r| self.resolve(r))),
        };
        // (a station by its station, as before there were places; a place a few metres away)
        let same = |v: &Endpoint, e: &Endpoint| match v.station {
            Some(st) => e.station == Some(st),
            None => v.pos.dist_m(&e.pos) < 10.0,
        };
        if via_ep.iter().any(|v| same(v, &to_ep) || matches!(&from_ep, Some(Ok(e)) if same(v, e))) {
            return Err("a via station or place is an end of the journey".into());
        }
        let ends = || match &from_ep {
            Some(Ok(ep)) => {
                let (e, a) = rayon::join(|| self.reach_and_beyond(&to_ep, &profile, reach, far, true), || self.reach_and_beyond(ep, &profile, reach, far, false));
                (e, Some(a))
            }
            _ => (self.reach_and_beyond(&to_ep, &profile, reach, far, true), None),
        };
        // and the stops near each via: walked from to it as to a destination, and to from it as from a start (without
        // vias no join: a plain plan's ends are searched as ever, with no work handed to another thread)
        let (((egress, far_egress), access), via_reach) = match via_ep.is_empty() {
            true => (ends(), Vec::new()),
            false => rayon::join(ends, || via_ep.iter().map(|ep| rayon::join(|| self.reach_and_beyond(ep, &profile, reach, far, true), || self.reach_and_beyond(ep, &profile, reach, far, false))).collect::<Vec<_>>()),
        };
        let to_end = WalkEnd { name: to_ep.place.name.clone(), pos: to_ep.pos, stop: None, end: egress.end.clone() };
        let via_ends: Vec<ViaEnd> = via_ep
            .iter()
            .zip(&via_reach)
            .zip(&req.via)
            .map(|((ep, ((to, _), (on, _))), v)| {
                let end = |e: &End| WalkEnd { name: ep.place.name.clone(), pos: ep.pos, stop: None, end: e.clone() };
                ViaEnd { to: end(&to.end), from: end(&on.end), station: ep.station, stay: v.stay_s as i64 }
            })
            .collect();
        // shortcut: the router walks from a via's place only to a stop, never straight to the next via's place, so two
        // places in a row within the longest walk of each other (or one place twice) find no journey: refused here
        // instead. That also refuses two such places a ride apart (1 km, a tram between them) that would be found.
        // Revisit, with a place-to-place walk in the router, when the app sends more than one via.
        let places_near = |j: usize| via_ep[j].station.is_none() && via_ep[j + 1].station.is_none() && self.walk_between(&via_ends[j].from, &via_ends[j + 1].to, &profile, reach).is_some();
        if (0..via_ends.len().saturating_sub(1)).any(places_near) {
            return Err("two via places in a row are within walking distance of each other: give them as one via with both stays".into());
        }
        // Straight on foot from the start to the first via and from the last to the destination, timed as the walk is
        // drawn: not through the stop nearest to both (two points 5 min apart are not 15 min each from it).
        // (the start's end made only through vias: a plain plan clones nothing for it)
        let (first_walk, last_walk) = match via_ends.is_empty() {
            true => (None, None),
            false => rayon::join(
                || match (&from_ep, &access, via_ends.first()) {
                    (Some(Ok(ep)), Some((a, _)), Some(v)) => self.walk_between(&WalkEnd { name: ep.place.name.clone(), pos: ep.pos, stop: None, end: a.end.clone() }, &v.to, &profile, far),
                    _ => None,
                },
                || via_ends.last().and_then(|v| self.walk_between(&v.from, &to_end, &profile, far)),
            ),
        };
        // (the destination walked to straight from the last via is reached as from a stop near it)
        if egress.stops.is_empty() && far_egress.is_empty() && last_walk.is_none() {
            return Err(NO_STOP.into());
        }
        // a station's own stops are changed between there as at any station (they are at no walk from its place)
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
        // with the stops and the straight walks beyond the longest walk (`long_walk_search`): a journey through one of
        // them is one with a longer walk
        let via_wide: Vec<[Vec<(StopIdx, Secs)>; 2]> = via_reach.iter().map(|((to, far_to), (on, far_on))| [to.stops.iter().chain(far_to).copied().collect(), on.stops.iter().chain(far_on).copied().collect()]).collect();
        let via_wide: Vec<kante_raptor::Via> = via
            .iter()
            .zip(&via_wide)
            .enumerate()
            .map(|(j, (v, w))| kante_raptor::Via { arrive: &w[0], leave: &w[1], from_origin: first_walk.filter(|_| j == 0), to_dest: last_walk.filter(|_| j + 1 == n_via), ..*v })
            .collect();
        let via_far = via_reach.iter().any(|((_, a), (_, b))| !a.is_empty() || !b.is_empty()) || first_walk.is_some_and(|w| w > reach) || last_walk.is_some_and(|w| w > reach);
        // (a stop's walk to or from a via within the longest walk is timed within it, and a straight one as it is)
        let far_via = |j: &Journey| j.legs.iter().any(|l| matches!(*l, Leg::ToVia { dep, arr, .. } | Leg::FromVia { dep, arr, .. } if arr - dep > reach));
        // (searched as so much farther: an arrival through one of them counts that much later)
        let egress_wide: Vec<(StopIdx, Secs)> = egress.stops.iter().copied().chain(far_egress.iter().map(|&(s, secs)| (s, secs + LONG_WALK_SAVES))).collect();
        // (stops nothing calls at these days are no stops to arrive at: no search then, which would look through
        // two days of the whole timetable for a way there)
        // The least stays at the vias together. Through vias (with a stay or none: the ride to one may be a long one
        // too) every search runs from each date that can find one of its journeys (`by_day`), and the days looked at
        // reach as far; without, as ever, those around the time asked.
        let stays: Secs = via.iter().map(|v| v.stay).sum();
        let through = !via.is_empty();
        // A request through vias: what its searches made and dropped goes back to the system once, when it ends (also
        // when it fails): glibc would keep it in its arenas, and `malloc_trim` after each search takes their locks so often.
        struct Released;
        impl Drop for Released {
            fn drop(&mut self) {
                kante_core::pool::released();
            }
        }
        let _released = through.then_some(Released);
        let latest = if through { self.last_time() + live.map_or(0, |l| l.max_delay().max(0)) } else { 0 };
        // (without: one day's conversion, as on main)
        let plain_day = asked.service_time().0;
        let days = |from: i64, to: i64| if through { served_days(from, to, latest) } else { plain_day - 1..=plain_day + 2 };
        // (a straight walk from the last via, within the longest walk or beyond it, is as a stop served then)
        let to_served = |days: &std::ops::RangeInclusive<Date>| (self.served(&egress.stops, days) || last_walk.is_some_and(|w| w <= reach), self.served(&far_egress, days) || last_walk.is_some_and(|w| w > reach));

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
            via: &via,
        };

        // ---- on-board plan: one search from inside the vehicle
        if let Some(ob) = &req.onboard {
            let (trip, tdate) = crate::api::onboard_of(self, ob).map_err(|e| e.1)?;
            let t = req.time.unwrap_or(now).unix();
            let n = tt.pattern_stops(tt.trips[trip as usize].pattern).len();
            let tl = live.and_then(|l| l.trip(tdate, trip));
            let arr_live = |p: usize| time::to_unix(tdate, tt.arr(trip, p)) + tl.map(|l| l.arr_delay_at(p) as i64).unwrap_or(0);
            let next = match ob.next_seq {
                // (stop 0 has no arrival to ride to: an id there or past the end is as if not sent)
                Some(s) if (1..n).contains(&(s as usize)) => s as usize,
                _ => (1..n).find(|&p| arr_live(p) >= t).ok_or("that trip has already finished")?,
            };
            let at = t.min(arr_live(next));
            let (qdate, qsecs) = time::from_unix(at);
            // (through vias: the rides after the trip, for sixteen hours on, as a search from a time first looks)
            let ahead = 16 * 3600;
            let (to_near, to_far) = to_served(&days(at, at + ahead as i64));
            query.date = qdate;
            query.from = qsecs;
            query.onboard = Some(Onboard { trip, date: tdate, next_pos: next as u16 });
            let journeys = long_walk_search(&[], &far_egress, &far_via, to_near, to_far || (to_near && via_far), |wide| {
                let q = if wide { Query { egress: &egress_wide, via: &via_wide, ..query } } else { query };
                if through { by_day(&q, qsecs, ahead, latest, |q| self.router.plan(q)) } else { self.router.plan(&q) }
            });
            let stops = tt.pattern_stops(tt.trips[trip as usize].pattern);
            let here = &tt.stops[stops[next] as usize];
            let badge = self.line_badge(trip);
            let from_place = model::Place {
                id: format!("coord:{:.6},{:.6}", here.pos.lat_deg(), here.pos.lon_deg()),
                kind: "coord",
                name: format!("On board {} to {}", line_title(&badge), tt.str(tt.trips[trip as usize].headsign)),
                detail: None,
                lat: here.pos.lat_deg(),
                lon: here.pos.lon_deg(),
                modes: None,
                dist_m: None,
                ..Default::default()
            };
            let from_end = WalkEnd { name: from_place.name.clone(), pos: here.pos, stop: None, end: End::exact(here.pos, None) };
            // six that keep to the longest walk, and beside them up to six with a longer one
            let from_far = |j: &Journey| matches!(j.legs.last(), Some(Leg::Egress { from, .. }) if far_egress.iter().any(|&(f, _)| f == *from)) || far_via(j);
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
            let shape = |j: &Journey| self.journey(j, qdate, &from_end, &to_end, None, to_ep.station, &profile, margin, opt.flatter_changes, max_walk, live, Some(&memo), &via_ends);
            // (a change moved to another stop could leave out a via, or its stay)
            let mut out: Vec<model::Journey> = shown.par_iter().map(|j| if via.is_empty() { self.with_leeway(j, &lw, shape) } else { shape(j) }).collect();
            keep_forward(&mut out);
            App::fold_other_ways(&mut out);
            return Ok(model::PlanResponse {
                from: from_place,
                to: to_ep.place,
                journeys: out,
                walk_only: None,
                earlier: None,
                later: None,
                took_ms: t0.elapsed().as_secs_f64() * 1e3,
                realtime: live.is_some(),
            });
        }

        // ---- door-to-door plan
        let from_ep: Endpoint = from_ep.ok_or("from is required")??;
        let (access, far_access) = match access {
            Some(a) => a,
            None => self.reach_and_beyond(&from_ep, &profile, reach, far, false),
        };
        let from_end = WalkEnd { name: from_ep.place.name.clone(), pos: from_ep.pos, stop: None, end: access.end.clone() };
        query.access = &access.stops;
        // (a journey that starts at one of the far ones counts as leaving that much earlier: `Query::access_late`)
        let access_wide: Vec<(StopIdx, Secs)> = access.stops.iter().chain(&far_access).copied().collect();
        let access_late: Vec<Secs> = access.stops.iter().map(|_| 0).chain(far_access.iter().map(|_| LONG_WALK_SAVES)).collect();
        // What to search: forward from a time, or backward from a deadline.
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
        // Through vias a journey arriving by a time leaves at least their stays before it: the departures searched end
        // that much earlier.
        let back = if matches!(dir, Dir::ArriveBy(_)) { stays } else { 0 };
        let days = match dir {
            // (the last look ahead searches from 32 h and a second on, for 16 h)
            Dir::After(t) => days(t, t + 48 * 3600 + 1),
            Dir::Before(t) => days(t - 14 * 3600, t + 2 * 3600),
            Dir::ArriveBy(t) => days(t - (14 * 3600 + back) as i64, t - back as i64),
        };
        let (to_near, to_far) = to_served(&days);
        let (from_near, from_far) = (self.served(&access.stops, &days) || first_walk.is_some_and(|w| w <= reach), self.served(&far_access, &days) || first_walk.is_some_and(|w| w > reach));
        // The journeys within the longest walk and, beside them, those worth a longer one (`long_walk_search`). No
        // search from or to stops nothing calls at.
        let search_near = to_near && from_near;
        let search_wide = (to_far && (from_near || from_far)) || (from_far && to_near) || (search_near && via_far);
        // (one of its searches: with the far stops beside the others, or without)
        let search_one = |q: &Query, wide: bool, from: Secs, total: Secs, chunks: i32| {
            let q = if wide { Query { access: &access_wide, access_late: &access_late, egress: &egress_wide, via: &via_wide, ..*q } } else { *q };
            if through { by_day(&q, from, total, latest, |q| self.range(q, q.from, total, chunks)) } else { self.range(&q, from, total, chunks) }
        };
        let search = |q: &Query, from: Secs, total: Secs, chunks: i32| long_walk_search(&far_access, &far_egress, &far_via, search_near, search_wide, |wide| search_one(q, wide, from, total, chunks));

        const WANT: usize = 6;
        // (a journey that walks to or from a stop beyond the longest walk)
        let is_far = |far: &[(StopIdx, Secs)], s: StopIdx| far.iter().any(|&(f, _)| f == s);
        let is_long = |j: &Journey| {
            matches!(j.legs.first(), Some(Leg::Access { to, .. }) if is_far(&far_access, *to)) || matches!(j.legs.last(), Some(Leg::Egress { from, .. }) if is_far(&far_egress, *from)) || far_via(j)
        };
        let mut picked: Vec<Journey> = Vec::new();
        let mut qdate = 0;
        if search_near || search_wide {
            match dir {
                Dir::After(t) => {
                    let (d, s) = time::from_unix(t);
                    qdate = d;
                    query.date = d;
                    // Look four hours ahead first; only a thin timetable
                    // (night, mountain lines) needs the long look.
                    let run_q = |wide: bool, from: Secs, total: Secs, chunks: i32| search_one(&query, wide, from, total, chunks);
                    let (mut near_4h, mut wide_4h) = (None, None);
                    picked = long_walk_search(&far_access, &far_egress, &far_via, search_near, search_wide, |wide| {
                        let r = run_q(wide, s, 4 * 3600, 4);
                        if wide {
                            wide_4h = Some(r.clone());
                        } else {
                            near_4h = Some(r.clone());
                        }
                        r
                    });
                    // Options leaving in the last stretch may still be
                    // beaten by something just outside the search. (Three within the longest walk: one with a
                    // longer walk is no reason not to look for them further on.)
                    let safe = picked.iter().filter(|j| j.dep <= s + 4 * 3600 - 1800).count();
                    if picked.iter().filter(|j| j.dep <= s + 4 * 3600 - 1800 && !is_long(j)).count() >= 3 {
                        picked.truncate(safe.max(1).min(picked.len()));
                    } else {
                        // Reuse the 4h search and scan only the remaining 12 hours, then Pareto-merge.
                        picked = long_walk_search(&far_access, &far_egress, &far_via, search_near, search_wide, |wide| {
                            let mut all = if wide {
                                wide_4h.clone().unwrap_or_default()
                            } else {
                                near_4h.clone().or_else(|| wide_4h.clone()).unwrap_or_default()
                            };
                            all.extend(run_q(wide, s + 4 * 3600 + 1, 12 * 3600 - 1, 3));
                            pareto_merge(all)
                        });
                    }
                    // Nothing leaves in sixteen hours (asked on Saturday evening, in a village whose bus does not
                    // run on Sundays): the first journeys after that, as far as two days from now. Sixteen hours
                    // at a time, each from its own date: the router knows the day before a query's date and the
                    // day after, no further.
                    for hours in [16, 32] {
                        if !picked.is_empty() {
                            break;
                        }
                        let (d, s) = time::from_unix(t + hours * 3600);
                        qdate = d;
                        query.date = d;
                        picked = search(&query, s + 1, 16 * 3600, 4);
                    }
                }
                Dir::Before(t) | Dir::ArriveBy(t) => {
                    let by_arrival = matches!(dir, Dir::ArriveBy(_));
                    for total in [4 * 3600, 14 * 3600] {
                        let (d, s) = time::from_unix(t - (total + back) as i64);
                        qdate = d;
                        query.date = d;
                        let limit = s + total + back;
                        // "Earlier" pages end at a departure time: search two
                        // hours past it so that journeys leaving later can
                        // still rule out slower ones that leave before it.
                        let tail = if by_arrival { 0 } else { 2 * 3600 };
                        // Journeys must arrive by `limit`: the engine need not explore later ones.
                        query.max_arr = by_arrival.then_some(limit);
                        picked = search(&query, s, total + tail, if tail > 0 { 6 } else { 4 }).into_iter().filter(|j| if by_arrival { j.arr <= limit } else { j.dep <= limit }).collect();
                        // (three within the longest walk, as when looking ahead)
                        if picked.iter().filter(|j| !is_long(j)).count() >= 3 {
                            break;
                        }
                    }
                }
            }
        }

        // The journeys within the longest walk are shown as if there were no others: the first `WANT` of them (the
        // last, before a time), less those far slower than the best of them (`page`), and the pages go on from
        // them. The journeys with a longer walk are shown beside them — those leaving in the same stretch of time,
        // `WANT` at most, less those far slower than the best of them — and never in their place. With none within
        // the longest walk, they are the answer.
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
        // the journey arriving first is added back for searches that leave at a time (and their pages), not for
        // "arrive by", where it is not what was asked for
        let rescue = !matches!(dir, Dir::ArriveBy(_));
        let (near, near_pages) = page(near, rescue);
        let (long, long_pages) = page(long, rescue);
        let pages = near_pages.or(long_pages);
        let mut picked = near;
        picked.extend(long);
        picked.sort_by_key(|j| (j.dep, j.arr, j.transfers));
        let lw = Leeway { date: qdate, footpaths: query.footpaths, speed: profile.speed_mps, margin, modes: query.modes, live, access: &access.stops, egress: &egress.stops };
        let memo = PlanMemo::default();
        let shape = |j: &Journey| self.journey(j, qdate, &from_end, &to_end, from_ep.station, to_ep.station, &profile, margin, opt.flatter_changes, max_walk, live, Some(&memo), &via_ends);
        let mut journeys: Vec<model::Journey> = picked
            .par_iter()
            // each change at the best stop where it works, with the other ways (not with a via: see on-board above)
            .map(|j| if via.is_empty() { self.with_leeway(j, &lw, shape) } else { shape(j) })
            .collect();
        // a journey's last walk is timed by the walk drawn, in travel order (the stop search ran the other way): one
        // that then arrives after the time asked to arrive by is not one to take
        if let Dir::ArriveBy(t) = dir {
            journeys.retain(|j| j.arr <= t);
        }
        // No journey that goes back in time leaves the engine, whatever the live data says (the live overlay keeps
        // every trip's times running forward, and a trip that goes on as another takes its lateness along: this
        // is the last guard)
        keep_forward(&mut journeys);
        // one journey for each, its other ways inside it
        App::fold_other_ways(&mut journeys);

        let start = match dir {
            Dir::After(t) => t,
            Dir::Before(t) | Dir::ArriveBy(t) => journeys.last().map(|j| j.dep).unwrap_or(t),
        };
        // (a walk goes through no via)
        let walk_only = if req.page.is_none() && via.is_empty() { self.direct_walk(&from_end, &to_end, start, &profile) } else { None };

        let earlier = pages.map(|(first, _)| format!("e:{}", time::to_unix(qdate, first) - 60));
        let later = pages.map(|(_, last)| format!("l:{}", time::to_unix(qdate, last) + 60));
        Ok(model::PlanResponse {
            from: from_ep.place,
            to: to_ep.place,
            journeys,
            walk_only,
            earlier,
            later,
            took_ms: t0.elapsed().as_secs_f64() * 1e3,
            realtime: live.is_some(),
        })
    }

    pub fn walk_direct(&self, req: &model::WalkRequest) -> Result<model::WalkLeg, String> {
        // a walk asked for a time avoids ways closed then (opening hours); without one, every way is open
        let profile = WalkProfile { at: req.time.map(Moment::walk_time), ..profile_from(&req.options) };
        let now = req.time.unwrap_or_else(Moment::now).unix();
        let end = |r: &model::PlaceRef| -> Result<WalkEnd, String> {
            // a boarding point: on its own platform and floor, as in a journey's change
            if let Some(q) = r.quay.as_deref().filter(|q| !q.is_empty()) {
                let s = *self.quays_of(q).first().ok_or_else(|| format!("unknown quay {q}"))?;
                return Ok(self.stop_end(s));
            }
            let p = self.resolve(r)?;
            // a place: from the point or its building's doors, as the stop search takes it; a station or a point
            // given exactly (where a station model's own paths begin): straight from it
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
        // on the move: the walk sets out the way the walker is going (a point, not a boarding point)
        if let (Some(deg), None) = (req.from.heading.filter(|d| d.is_finite()), ea.stop) {
            ea.end.heading = Some(kante_walk::Heading { at: ea.pos, deg: deg.rem_euclid(360.0) });
        }
        let limit = req.limit_s.filter(|l| l.is_finite() && *l >= 0.0);
        // a change asked again (after a live platform change or a delay), with the time there is for it: walked and
        // timed as a journey's change is (change_walk): by its footpath when there is one between the two, else each
        // walk as drawn
        if let (Some(room), Some(sa), Some(sb)) = (limit, ea.stop, eb.stop) {
            // timed as drawn, or with no path as the straight line is
            let mut w = self.walk_leg("direct", &ea, &eb, now, now, &profile);
            // (a footpath with no path mapped is the planner's estimate: its time, as planned)
            let footpath = self.footpaths_for(&profile).get(sa, sb);
            if let Some((v, f)) = footpath {
                let secs = walk_secs(v as f32, f as f32, profile.speed_mps).ceil() as i64;
                w.duration_s = secs;
                w.arr = now + secs;
                w.official_min_s = self.tt.official_transfer(sa, sb);
                if w.approximate {
                    // its one direction ("Walk about …") has the walk's time
                    if let Some(st) = w.steps.first_mut() {
                        st.dur_s = secs as u32;
                    }
                }
            }
            let margin = req.options.transfer_margin_s.clamp(0, 1800) as i64;
            let mut out = self.change_walk(&w, sa, sb, room as i64, margin, &profile, req.options.flatter_changes, footpath.is_none(), None).unwrap_or(w);
            out.kind = "direct";
            return Ok(out);
        }
        Ok(self.walk_leg_within("direct", &ea, &eb, now, now, &profile, limit))
    }
}

/// The traveller's longest walk, in seconds.
pub(crate) fn longest_walk(o: &model::PlanOptions) -> Secs {
    (o.max_walk_min.clamp(1.0, 90.0) * 60.0) as Secs
}

/// How far the stops beyond the walk `reach` are looked at, for a journey that is far better for a longer walk (see
/// `App::plan`): twice as far. No farther than `reach` (none) when asked to arrive by a time, for a step-free walker
/// or one in a wheelchair, and when `reach` is already more than the traveller's longest walk (taken because there
/// was nothing within it).
pub(crate) fn far_reach(arrive_by: bool, profile: &WalkProfile, reach: Secs, longest_walk: Secs) -> Secs {
    match arrive_by || profile.wheelchair || profile.is_step_free() || reach > longest_walk {
        true => reach,
        false => (2 * reach).min(FARTHEST_REACH),
    }
}

/// A walk beyond the traveller's longest is worth it where the journey gets there this much sooner than those that
/// keep to it, or leaves this much later, or the two together.
const LONG_WALK_SAVES: Secs = 30 * 60;
/// No stop farther than this walk is looked at.
const FARTHEST_REACH: Secs = 90 * 60;
/// `PlanWalk` draws no walk between ends farther apart than this, as the crow flies: a journey's own walks stay
/// within [`FARTHEST_REACH`] at the fastest pace (3 m/s: 16.2 km), and a longer one would search much of the country's
/// walking network for an answer nobody walks.
const LONGEST_WALK_M: f32 = 20_000.0;

/// Are these two ends near enough for `PlanWalk` to walk between ([`LONGEST_WALK_M`])?
fn walkable(a: &LatLon, b: &LatLon) -> Result<(), String> {
    match a.dist_m(b) {
        d if d <= LONGEST_WALK_M => Ok(()),
        d => Err(format!("too far to walk: {:.1} km as the crow flies (at most {:.0} km)", d / 1000.0, LONGEST_WALK_M / 1000.0)),
    }
}

/// Pareto-filter a union of range-search journeys over `(dep ↑, arr ↓, transfers ↓)`.
fn pareto_merge(mut all: Vec<Journey>) -> Vec<Journey> {
    keep_best(&mut all);
    all
}

/// The journeys within the traveller's longest walk and, beside them, those worth a longer one. `search(false)`
/// searches with the stops within the longest walk (worth doing: `near`); `search(true)` with those beyond it as
/// well (`far_access`, `far_egress`: stop and seconds; worth doing: `wide`), handicapped by [`LONG_WALK_SAVES`]: a
/// journey that starts at one counts as leaving that much earlier (`Query::access_late`), one that ends at one as
/// arriving that much later.
///
/// A journey that walks to or from a via farther than the longest walk (`far_via`) is one through a far stop too, as
/// it is: its search has those stops beside the others, with nothing added.
///
/// The handicapped search comes first. With no journey through a far stop in its answer, that answer is the one
/// within the longest walk (nothing in it was beaten by a journey that is not there), and it is the only search:
/// most questions. Otherwise the journeys within the longest walk are searched on their own — one that a
/// longer walk beats by half an hour is not in the first answer, and it is still what a traveller who keeps to
/// their longest walk takes — and those through a far stop are added where they are worth it ([`with_long_walks`]).
fn long_walk_search(far_access: &[(StopIdx, Secs)], far_egress: &[(StopIdx, Secs)], far_via: &dyn Fn(&Journey) -> bool, near: bool, wide: bool, mut search: impl FnMut(bool) -> Vec<Journey>) -> Vec<Journey> {
    if !wide {
        return if near { search(false) } else { Vec::new() };
    }
    let is_far = |far: &[(StopIdx, Secs)], s: StopIdx| far.iter().any(|&(f, _)| f == s);
    let mut handicapped = search(true);
    // the journeys through a far stop, with the times they really have
    let mut long: Vec<Journey> = Vec::new();
    handicapped.retain_mut(|j| {
        let mut far = far_via(j);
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

/// The journeys within the traveller's longest walk (`near`, as they were searched) and, beside them, those with a
/// longer walk (`long`, with the times they really have) that are worth it. By departure.
///
/// Worth it: against every journey within the longest walk that leaves less than [`LONG_WALK_SAVES`] before it, or
/// after it, it has [`LONG_WALK_SAVES`] in hand, counting the minutes it arrives sooner and the minutes it leaves
/// later. One that leaves that much earlier is another departure: it says nothing about this one (the bus at 21:26
/// does not make the last train at 22:26 and a walk home pointless, when the next bus arrives at five). Arriving
/// later counts against it; leaving earlier does not count for or against (whoever asked wants to be there).
fn with_long_walks(near: Vec<Journey>, long: Vec<Journey>) -> Vec<Journey> {
    let worth = |j: &Journey| !near.iter().any(|k| j.dep - k.dep < LONG_WALK_SAVES && (j.dep - k.dep).max(0) + (k.arr - j.arr) < LONG_WALK_SAVES);
    let mut all: Vec<Journey> = long.into_iter().filter(worth).collect();
    all.extend(near);
    all.sort_by_key(|j| (j.dep, j.arr, j.transfers));
    all
}

/// The days the searches for a journey leaving from `from` to `to` (unix) can reach: from the day before the one (or
/// through vias the first whose trips can still run then, [`first_day`]) to two days after the other.
fn served_days(from: i64, to: i64, latest: Secs) -> std::ops::RangeInclusive<Date> {
    first_day(from, latest).min(time::from_unix(from).0 - 1)..=time::from_unix(to).0 + 2
}

/// The first service day one of whose trips can still run at `from` (unix): `latest` is the timetable's last stop time
/// and the longest delay, from the start of the service day (34:05 is 10:05 on the day after, 48:10 00:10 two days on).
fn first_day(from: i64, latest: Secs) -> Date {
    let mut d = time::from_unix(from).0;
    while from <= time::to_unix(d - 1, latest) {
        d -= 1;
    }
    d
}

/// The dates to search from for journeys through vias that leave from `from` to `to` (unix). A query knows
/// the services of the day before its date, of its date and of the day after. So the journeys whose first service day
/// is `d` are found from `d + 1`, with rides of `d` to `d + 2`; and `d` is at the latest the day of `to`, at the
/// earliest the first whose trips can still run at `from` ([`first_day`]).
// shortcut: a journey with rides of more than three service days is not found: the last one's begins 72 h after the
// first one's, so a ride at 25:00 needs two days to get there, one at 45:00 only a stay of 12 h and as long a wait. Nor
// is one of three whose first ride is of the day after `to`'s (past midnight, after a walk or a stay at the start).
// Upgrade to a router that knows more days when such journeys are asked for.
fn via_dates(from: i64, to: i64, latest: Secs) -> std::ops::RangeInclusive<Date> {
    first_day(from, latest) + 1..=time::from_unix(to).0 + 1
}

/// The journeys `search` finds through vias for departures from `from` to `from + total` (seconds of
/// `q.date`): those from every date that can find one of them ([`via_dates`]) together, their times counted from
/// `q.date`. `latest`: see [`via_dates`]. `search` is given the query from each date, its `from` the departures' first.
fn by_day(q: &Query, from: Secs, total: Secs, latest: Secs, search: impl Fn(&Query) -> Vec<Journey>) -> Vec<Journey> {
    let start = time::to_unix(q.date, 0);
    let mut all: Vec<Journey> = Vec::new();
    for date in via_dates(start + from as i64, start + (from + total) as i64, latest) {
        let by = (time::to_unix(date, 0) - start) as Secs;
        let mut found = search(&Query { date, from: from - by, max_arr: q.max_arr.map(|t| t - by), ..*q });
        found.iter_mut().for_each(|j| shift(j, by));
        all.append(&mut found);
    }
    keep_best(&mut all);
    all
}

/// Counts the times of `j` from `by` seconds sooner.
fn shift(j: &mut Journey, by: Secs) {
    j.dep += by;
    j.arr += by;
    for leg in &mut j.legs {
        let (Leg::Access { dep, arr, .. } | Leg::Ride { dep, arr, .. } | Leg::Transfer { dep, arr, .. } | Leg::Egress { dep, arr, .. } | Leg::ToVia { dep, arr, .. } | Leg::FromVia { dep, arr, .. }) = leg;
        *dep += by;
        *arr += by;
    }
}

/// The journeys of several searches together, by departure: an option is dropped when another leaves no earlier,
/// arrives no later and needs no more changes.
fn keep_best(all: &mut Vec<Journey>) {
    all.sort_by_key(|j| (j.dep, j.arr, j.transfers));
    let dominated = |a: &Journey| all.iter().any(|b| b.dep >= a.dep && b.arr <= a.arr && b.transfers <= a.transfers && (b.dep > a.dep || b.arr < a.arr || b.transfers < a.transfers));
    let keep: Vec<bool> = all.iter().map(|j| !dominated(j)).collect();
    let mut it = keep.into_iter();
    all.retain(|_| it.next().unwrap_or(true));
    all.dedup_by(|a, b| a.dep == b.dep && a.arr == b.arr && a.transfers == b.transfers);
}

fn long_walk_alert(leg: usize, whither: &str, longest_walk: Secs) -> model::JourneyAlert {
    model::JourneyAlert { severity: "info", kind: "long-walk", leg: Some(leg), text: format!("The walk {whither} is longer than your maximum walk of {} min", longest_walk / 60) }
}

/// What a plan answers when the destination has no stop within the walk.
const NO_STOP: &str = "no public transport stop within walking distance of the destination";

/// A change with less to spare after walking is tight (an alert says so).
const TIGHT_S: i64 = 90;

/// Whether the flatter walk `flat` of a change may replace the quicker `quick`, with `room` seconds for the walk: it
/// is timed as `quick` plus the seconds the walks drawn differ (never less), and both that and the flatter walk as
/// drawn must leave `in_hand` seconds (a walk can be drawn longer than its footpath times it: the flatter way must
/// fit as drawn, not only as timed); it climbs at least `less` metres less. The flatter way's extra
/// seconds and metres less climbed.
fn flatter_way(quick: &model::WalkLeg, flat: &model::WalkLeg, room: i64, in_hand: i64, less: u32) -> Option<model::FlatterWay> {
    if flat.approximate {
        return None;
    }
    let drawn = flat.drawn_s?;
    let extra = (drawn - quick.drawn_s?).max(0);
    if flat.climb_m + less > quick.climb_m && less > 0 {
        return None;
    }
    if (quick.duration_s + extra).max(drawn) + in_hand > room {
        return None;
    }
    Some(model::FlatterWay { extra_s: extra, less_climb_m: quick.climb_m.saturating_sub(flat.climb_m) })
}

/// How a walker avoiding hills walks a change (their own way `w`, the way a walker minding hills a little takes
/// `quick`, both drawn within the time there is).
#[derive(Debug, PartialEq)]
enum AvoidChoice {
    /// Their way, timed as the quicker one and the seconds more it takes.
    Flatter(model::FlatterWay),
    /// Their way as it is: no longer, and no flatter, than the quicker one.
    AsItIs,
    /// There is no room for their way: the quicker one.
    Quicker,
}

fn avoid_choice(quick: &model::WalkLeg, w: &model::WalkLeg, room: i64, untight: i64) -> AvoidChoice {
    match flatter_way(quick, w, room, untight, 0) {
        Some(f) if f.extra_s > 0 || f.less_climb_m > 0 => AvoidChoice::Flatter(f),
        Some(_) => AvoidChoice::AsItIs,
        None => AvoidChoice::Quicker,
    }
}

/// A change's walk longer as drawn than the time there is (`room`) and than it is timed: timed as drawn, so that the
/// change says it is missed. Not where the timetable gives a minimum change time: the walk is drawn between the
/// platforms' registry points, which can lie far apart, and that time is what people walk.
fn as_drawn(mut o: model::WalkLeg, room: i64) -> model::WalkLeg {
    let d = o.drawn_s.unwrap_or(o.duration_s);
    // longer as drawn than the room: missed, as drawn; timed longer than the room but drawn (the quickest way) within
    // it: made, as drawn
    if o.official_min_s.is_none() && ((d > room && d > o.duration_s) || (o.duration_s > room && d < o.duration_s)) {
        o.duration_s = d;
        o.arr = o.dep + d;
    }
    o
}

/// The flatter walk of a change, timed as the quicker one (`quick_s`) and the seconds more it takes; it says so when
/// it climbs at least 5 m less.
fn retimed(mut w: model::WalkLeg, quick_s: i64, f: model::FlatterWay) -> model::WalkLeg {
    w.duration_s = quick_s + f.extra_s;
    w.arr = w.dep + w.duration_s;
    w.flatter = (f.less_climb_m >= 5).then_some(f);
    w
}

/// A step-free walker's walk that starts or ends with a guess (through a building, onto another floor, or across
/// ground with no mapped way): taken only where nothing else reaches (kante_link::ends::reach_costs), and said.
fn unsure_alert(w: &model::WalkLeg, leg: Option<usize>, profile: &WalkProfile) -> Option<model::JourneyAlert> {
    (w.unsure_end && (profile.wheelchair || profile.is_step_free())).then(|| {
        // the end that is guessed: the start, the end, or both (a walk with no path at all: both)
        let (start, end) = match (w.approx_start.is_some(), w.approx_end.is_some()) {
            (false, false) => (true, true),
            ends => ends,
        };
        let at = match (w.kind, start, end) {
            ("transfer", _, _) => format!("for the change at {}", w.to.name),
            (_, true, true) if w.from.name != w.to.name => format!("at {} and at {}", w.from.name, w.to.name),
            (_, true, _) => format!("at {}", w.from.name),
            _ => format!("at {}", w.to.name),
        };
        model::JourneyAlert {
            severity: "warning",
            kind: "other",
            leg,
            text: format!("No step-free way is known {at}: this walk is guessed there (through a building, onto another floor, across a track, or across ground with no mapped way)"),
        }
    })
}

/// Leaves out (and logs) every journey that does not keep to the order of time: each ride's departure, its stops on
/// the way and its arrival (live where live) one after the other, no ride or walk starting before the ride or walk
/// before it has ended, every walk ending after it starts, and the journey arriving after it leaves. A change walk
/// that ends after the next ride has left is not time travel: the engine times such a walk as drawn on purpose,
/// with a `missed-connection` alert, so that the change says it is missed. (The
/// vehicle's arrival where you board and its departure where you get off are not the traveller's either: it may
/// come before you, and leave after; on board, the stop you are at may be the one you get off at.)
fn keep_forward(journeys: &mut Vec<model::Journey>) {
    let before = journeys.len();
    journeys.retain(runs_forward);
    if journeys.len() < before {
        eprintln!("plan: {} of {before} journeys left out: a time before the one before it", before - journeys.len());
    }
}
/// See [`keep_forward`].
fn runs_forward(j: &model::Journey) -> bool {
    let live = |t: Option<i64>, d: Option<i32>| t.map(|t| t + d.unwrap_or(0) as i64);
    // when the last ride arrived
    let mut arrived = i64::MIN;
    for leg in &j.legs {
        match leg {
            JLeg::Walk(w) => {
                if w.dep < arrived || w.arr < w.dep {
                    return false;
                }
                // a walk to the first stop ends before the ride leaves; a change walk may end after (missed)
                if w.kind != "transfer" {
                    arrived = arrived.max(w.arr);
                }
            }
            JLeg::Ride(r) => {
                let mut times: Vec<i64> = Vec::new();
                if !r.onboard {
                    times.extend(live(r.from.dep, r.from.dep_delay_s));
                }
                for c in r.intermediate.iter().filter(|c| !c.skipped) {
                    times.extend(live(c.arr, c.arr_delay_s));
                    times.extend(live(c.dep, c.dep_delay_s));
                }
                times.extend(live(r.to.arr, r.to.arr_delay_s));
                if times.first().is_some_and(|&t| t < arrived) || times.windows(2).any(|w| w[1] < w[0]) {
                    return false;
                }
                if let Some(&t) = times.last() {
                    arrived = t;
                }
            }
        }
    }
    j.dep <= j.arr
}

/// A page of journeys asked for (`PlanRequest::page`, as `PlanResponse::earlier`/`later` give it).
#[derive(Clone, Copy, Debug, PartialEq, serde::Deserialize)]
#[serde(try_from = "String")]
pub enum Page {
    /// `l:<unix>`: the journeys leaving from then on.
    Later(Moment),
    /// `e:<unix>`: the journeys leaving up to then.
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

/// A departure window is Pareto-optimal only within itself: a slow many-change option can survive because the faster
/// one that beats it leaves just after the window. Drop options that are far slower than the best while also needing
/// more changes. The options shown are those, and the one that arrives first if the filter dropped it (an overnight
/// journey that leaves in the evening and waits on the way can be the only one that arrives before the first morning
/// one). The pages before and after are taken from the options the filter keeps, as they were before that journey
/// was added back: they ask for what they always asked for, and a page that returns it again returns it with the
/// same id. `rescue` false (asked to arrive by a time): `main`'s options only. Returns the options to show (by
/// departure) and the departures the pages start from.
fn page(mut picked: Vec<Journey>, rescue: bool) -> (Vec<Journey>, Option<(Secs, Secs)>) {
    let Some(best) = picked.iter().min_by_key(|j| (j.arr - j.dep, j.transfers)).map(|j| (j.arr - j.dep, j.transfers)) else { return (picked, None) };
    let keep = |j: &Journey| j.transfers <= best.1 || (j.arr - j.dep) as f32 <= best.0 as f32 * 1.5 + 600.0;
    let first_arr = picked.iter().map(|j| j.arr).min().unwrap_or(0);
    // the one arriving first that the filter drops (if it keeps none that does): the fewest changes, then the latest
    let rescued = if !rescue || picked.iter().any(|j| keep(j) && j.arr == first_arr) {
        None
    } else {
        picked.iter().filter(|j| j.arr == first_arr).min_by_key(|j| (j.transfers, -j.dep)).cloned()
    };
    picked.retain(|j| keep(j));
    let pages = picked.first().map(|f| (f.dep, picked.last().map_or(f.dep, |l| l.dep)));
    if let Some(r) = rescued {
        let at = picked.partition_point(|j| (j.dep, j.arr) <= (r.dep, r.arr));
        picked.insert(at, r);
    }
    (picked, pages)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn plan_walk_refuses_ends_too_far_apart() {
        let bern = LatLon::from_deg(46.949, 7.439);
        assert!(walkable(&bern, &bern).is_ok());
        // Bern to Thun (about 26 km) is too far; Bern to Belp (about 8 km) is not
        assert!(walkable(&bern, &LatLon::from_deg(46.885, 7.494)).is_ok());
        let e = walkable(&bern, &LatLon::from_deg(46.758, 7.628)).unwrap_err();
        assert!(e.starts_with("too far to walk"), "{e}");
        // Geneva to Romanshorn
        assert!(walkable(&LatLon::from_deg(46.210, 6.142), &LatLon::from_deg(47.565, 9.379)).is_err());
    }

    #[test]
    fn the_step_free_alert_names_the_place_whose_end_is_guessed() {
        // review 7 (Neon): an access walk guessed only at the stop names the stop, not the address
        let pt = |name: &str| model::WalkPoint { name: name.into(), lat: 0.0, lon: 0.0, quay: None };
        let leg = |kind, s: Option<u32>, e: Option<u32>| model::WalkLeg {
            kind, from: pt("Home"), to: pt("Bern, Zytglogge"), dep: 0, arr: 0, duration_s: 0, distance_m: 0, climb_m: 0, descent_m: 0, flatter: None, stairs_up: 0,
            stairs_down: 0, lifts: 0, escalators: 0, step_free: false, unmapped_level_changes: 0, closed_m: 0, slack_s: None,
            official_min_s: None, approximate: s.is_none() && e.is_none(), geometry: vec![], levels: vec![], steps: vec![],
            door: None, start_door: None, covered: vec![], approx_start: s, approx_end: e, network: None,
            no_step_free_door: false, unsure_end: true, drawn_s: None,
        };
        let wc = WalkProfile::step_free(1.0);
        let text = |l: model::WalkLeg| unsure_alert(&l, Some(0), &wc).unwrap().text;
        assert!(text(leg("access", None, Some(3))).contains("known at Bern, Zytglogge:"));
        assert!(text(leg("access", Some(1), None)).contains("known at Home:"));
        assert!(text(leg("egress", Some(1), None)).contains("known at Home:"));
        assert!(text(leg("direct", Some(1), Some(3))).contains("known at Home and at Bern, Zytglogge:"));
        assert!(text(leg("access", None, None)).contains("known at Home and at Bern, Zytglogge:"));
        assert!(unsure_alert(&leg("access", None, Some(3)), Some(0), &WalkProfile::normal(1.0)).is_none());
    }

    fn j(dep: Secs, arr: Secs, transfers: u8) -> Journey {
        Journey { dep, arr, transfers, legs: vec![] }
    }
    const H: Secs = 3600;
    const M: Secs = 60;
    /// What `main`'s filter keeps and the pages it starts (picked sorted by departure).
    fn main_page(picked: &[Journey]) -> (Vec<Journey>, Option<(Secs, Secs)>) {
        let best = picked.iter().min_by_key(|j| (j.arr - j.dep, j.transfers)).map(|j| (j.arr - j.dep, j.transfers)).unwrap();
        let kept: Vec<Journey> = picked.iter().filter(|j| j.transfers <= best.1 || (j.arr - j.dep) as f32 <= best.0 as f32 * 1.5 + 600.0).cloned().collect();
        let pages = kept.first().map(|f| (f.dep, kept.last().unwrap().dep));
        (kept, pages)
    }
    /// The options of a page before `first` (departing at most `first`; `main`'s Before page) or after `last`.
    fn before(all: &[Journey], t: Secs) -> Vec<Journey> {
        page(all.iter().filter(|j| j.dep <= t).cloned().collect(), true).0
    }

    #[test]
    fn the_dates_searched_through_long_stays() {
        let mon = time::date_from_ymd(2026, 12, 14).unwrap();
        // from Monday 10:00 for four hours: from Monday too while a trip of Sunday's still runs (to 10:00), only from
        // Tuesday (which knows Monday to Wednesday) once they are over
        let t = time::to_unix(mon, 10 * H);
        assert_eq!(via_dates(t, t + 4 * 3600, 34 * H), mon..=mon + 1);
        assert_eq!(via_dates(t, t + 4 * 3600, 34 * H - 1), mon + 1..=mon + 1);
        // into Tuesday: those whose first ride is Tuesday's from Wednesday as well
        assert_eq!(via_dates(t, t + 16 * 3600, 30 * H), mon + 1..=mon + 2);
        assert_eq!(served_days(t, t + 16 * 3600, 30 * H), mon - 1..=mon + 3);
        // Wednesday 00:09: a trip of Monday at 48:10 still runs (Wednesday 00:10), so from Tuesday too, which knows
        // Monday; and on Monday 29 March 2027 at 00:09 (the clocks went forward on Sunday) one of Saturday at 47:10
        let wed = time::to_unix(mon + 2, 9 * 60);
        assert_eq!(first_day(wed, 48 * H + 600), mon);
        assert_eq!(via_dates(wed, wed + 3600, 48 * H + 600), mon + 1..=mon + 3);
        assert_eq!(served_days(wed, wed, 48 * H + 600), mon..=mon + 4);
        assert_eq!(first_day(wed, 48 * H + 539), mon + 1);
        let (sat, mon_dst) = (time::date_from_ymd(2027, 3, 27).unwrap(), time::date_from_ymd(2027, 3, 29).unwrap());
        let at = time::to_unix(mon_dst, 9 * 60);
        assert_eq!(first_day(at, 47 * H + 600), sat);
        assert_eq!(served_days(at, at, 0), mon_dst - 1..=mon_dst + 2);
    }

    #[test]
    fn journeys_found_from_several_dates_are_counted_from_one() {
        // (the clocks go forward on Sunday 28 March 2027: the service day before is an hour shorter)
        let sat = time::date_from_ymd(2027, 3, 27).unwrap();
        let by = (time::to_unix(sat + 1, 0) - time::to_unix(sat, 0)) as Secs;
        assert_eq!(by, 23 * H);
        let mut k = Journey { legs: vec![Leg::Egress { from: 0, dep: H, arr: 2 * H }], ..j(0, 2 * H, 1) };
        shift(&mut k, by);
        assert_eq!(k, Journey { legs: vec![Leg::Egress { from: 0, dep: 24 * H, arr: 25 * H }], ..j(23 * H, 25 * H, 1) });
        let mut all = vec![j(9 * H, 23 * H, 1), k.clone(), j(9 * H, 23 * H, 2), j(9 * H, 23 * H, 1), j(8 * H, 23 * H, 1)];
        keep_best(&mut all);
        assert_eq!(all, [j(9 * H, 23 * H, 1), k]);
    }

    #[test]
    fn a_walk_to_a_station_via_that_cuts_its_stay_is_followed_by_the_walk_on_after_it() {
        use kante_core::*;
        let pos = LatLon::from_deg(46.949, 7.439);
        let stop = Stop {
            gtfs_id: "q".into(),
            sloid: String::new(),
            station: 0,
            pos,
            label: String::new(),
            sectors: String::new(),
            precision: Precision::Edge,
            compass: -1,
            access: QuayAccess::Unknown,
            modes: 0,
        };
        let tt = Timetable {
            start_date: 0,
            n_days: 1,
            service_words: 1,
            strings: [""].into_iter().collect(),
            stations: vec![Station { gtfs_id: "b".into(), name: "b".into(), pos, didok: 0, stops: vec![0], weight: 1, modes: 0 }],
            stops: vec![stop],
            stop_pattern_off: vec![0, 0].into(),
            ..Timetable::default()
        };
        let app = App::bare(tt);
        let end = |name: &str| WalkEnd { name: name.into(), pos, stop: None, end: End::exact(pos, None) };
        let vias = [ViaEnd { to: end("b"), from: end("b"), station: Some(0), stay: 300 }];
        let profile = WalkProfile::normal(1.3);
        // straight from the start to the station `b`, there at 10:20, 5 min there, on from its own stop at `on`
        let from_via = |on: Secs| -> Vec<(i64, i64)> {
            let legs = vec![Leg::ToVia { via: 0, from: NONE, dep: 600 * M, arr: 620 * M }, Leg::FromVia { via: 0, to: 0, dep: on, arr: on }];
            let j = Journey { dep: 600 * M, arr: on, transfers: 0, legs };
            let shown = app.journey(&j, 0, &end("home"), &end("c"), None, None, &profile, 120, false, 1200, None, None, &vias);
            shown.legs.iter().filter_map(|l| match l {
                JLeg::Walk(w) if w.kind == "from_via" => Some((w.dep, w.arr)),
                _ => None,
            }).collect()
        };
        // on at 10:25 or later: there already, no walk on
        assert_eq!(from_via(625 * M), []);
        // the router had it on at 10:22 (the walk there drawn longer than it timed it): the walk on after the stay
        let after = time::to_unix(0, 625 * M);
        assert_eq!(from_via(622 * M), [(after, after)]);
    }

    /// Stations `q`, `b` and `c` 1 km apart (one stop each, `0`, `1` and `2`), and `t1` and `t2` from `q` by `b` to `c`
    /// at these minutes (on date 0).
    fn q_b_c(mins: [i32; 6]) -> App {
        use kante_core::*;
        let mut tt = Timetable { start_date: 0, n_days: 1, service_words: 1, strings: ["", "t1", "t2"].into_iter().collect(), ..Timetable::default() };
        for (n, id) in ["q", "b", "c"].into_iter().enumerate() {
            let pos = LatLon::from_deg(46.949 + 0.009 * n as f64, 7.439);
            tt.stations.push(Station { gtfs_id: id.into(), name: id.into(), pos, didok: 0, stops: vec![n as u32], weight: 1, modes: 0 });
            let (sloid, label, sectors) = (String::new(), String::new(), String::new());
            tt.stops.push(Stop { gtfs_id: id.into(), sloid, station: n as u32, pos, label, sectors, precision: Precision::Edge, compass: -1, access: QuayAccess::Unknown, modes: 0 });
        }
        tt.agencies = vec![Agency { gtfs_id: "a".into(), name: "A".into() }];
        tt.lines = vec![Line { gtfs_route_id: "1".into(), name: "1".into(), category: String::new(), mode: Mode::Bus, route_type: 0, agency: 0 }];
        tt.patterns = vec![Pattern { line: 0, stops_off: 0, n_stops: 3, trips_off: 0, n_trips: 2 }].into();
        (tt.pattern_stops, tt.pattern_flags) = (vec![0, 1, 2].into(), vec![0; 3].into());
        let trip = |gtfs_id| Trip { pattern: 0, service: 0, headsign: 0, short_name: 0, gtfs_id, sjyid: 0, flags: 0, headway_s: 0, pad: 0 };
        tt.trips = vec![trip(1), trip(2)].into();
        tt.set_times(&mins.iter().flat_map(|m| [m * 60, m * 60]).collect::<Vec<i32>>());
        tt.service_bits = vec![0b1, 0b1].into();
        (tt.stop_pattern_off, tt.stop_patterns) = (vec![0, 1, 2, 3].into(), vec![(0, 0), (0, 1), (0, 2)].into());
        App::bare(tt)
    }

    #[test]
    fn the_stays_at_a_station_after_a_place_are_neither_slack_nor_cut() {
        // `t1` 09:50 from `q` to `b` (10:00), a hut by `b` (1 min there), `b` itself after it (4 min there), on with
        // `t2` at 10:10 from `b`, with a minute's margin: the router has the walk from the hut reach `b` at 10:05
        let app = q_b_c([590, 600, 610, 600, 610, 620]);
        let at = |m: Secs| time::to_unix(0, m);
        let end = |name: &str| WalkEnd { name: name.into(), pos: app.tt.stops[1].pos, stop: None, end: End::exact(app.tt.stops[1].pos, None) };
        let vias = [ViaEnd { to: end("hut"), from: end("hut"), station: None, stay: 60 }, ViaEnd { to: end("b"), from: end("b"), station: Some(1), stay: 240 }];
        let ride = |trip, from_pos: u16, dep, arr| Leg::Ride { trip, date: 0, from_pos, to_pos: from_pos + 1, dep, arr, stay_seated: false, onboard: false };
        // at the hut at `hut`: the walk on from it, and whether the journey is kept
        let shape = |hut: Secs| {
            let legs = vec![ride(0, 0, 590 * M, 600 * M), Leg::ToVia { via: 0, from: 1, dep: 600 * M, arr: hut }, Leg::FromVia { via: 0, to: 1, dep: 36154, arr: 36300 }, ride(1, 1, 610 * M, 620 * M)];
            let j = app.journey(&Journey { dep: 590 * M, arr: 620 * M, transfers: 1, legs }, 0, &end("q"), &end("c"), None, None, &WalkProfile::normal(1.3), 60, false, 1200, None, None, &vias);
            let w = j.legs.iter().find_map(|l| match l {
                JLeg::Walk(w) if w.kind == "from_via" => Some(w.clone()),
                _ => None,
            });
            (w.unwrap(), runs_forward(&j))
        };
        // there in time: the 4 min at `b` and the margin are no slack
        let (w, kept) = shape(36090);
        assert!(kept);
        assert_eq!(w.slack_s, Some(at(610 * M) - w.dep - w.duration_s - 60 - 240));
        // the walk there drawn longer than the router timed it: after the minute at the hut and the walk, too little
        // time is left for the 4 min at `b`: no journey
        let (w, kept) = shape(36270);
        assert!(!kept, "{} {}", w.dep, w.arr);
    }

    #[test]
    fn a_longer_walk_only_where_it_is_far_better() {
        let jn = |dep: Secs, arr: Secs| Journey { dep, arr, transfers: 0, legs: vec![] };
        let times = |js: &[Journey]| js.iter().map(|j| (j.dep, j.arr)).collect::<Vec<_>>();
        let got = |near: &[Journey], long: &[Journey]| times(&with_long_walks(near.to_vec(), long.to_vec()));
        // the last train and a 25 minute walk, home at 00:10, or the first bus at five: both
        let (bus, walk) = (jn(23 * H + 26 * M, 29 * H + 26 * M), jn(22 * H + 26 * M, 24 * H + 10 * M));
        assert_eq!(got(std::slice::from_ref(&bus), std::slice::from_ref(&walk)), times(&[walk.clone(), bus.clone()]));
        // and with a bus an hour before that train, home at 22:10: another departure, the walk home still stands
        let before = jn(21 * H + 26 * M, 22 * H + 10 * M);
        assert_eq!(got(&[before.clone(), bus.clone()], std::slice::from_ref(&walk)), times(&[before, walk.clone(), bus.clone()]));
        // from the far station at 10:05, there at 10:59; the bus from the near stop leaves at 09:55 and is there at
        // 11:00: ten minutes later out and a minute sooner there is not worth the walk
        let near = [jn(9 * H + 55 * M, 11 * H)];
        assert_eq!(got(&near, &[jn(10 * H + 5 * M, 10 * H + 59 * M)]), times(&near));
        // leaving 20 minutes later and arriving 15 minutes sooner is: 35 minutes in hand, and the bus stays
        assert_eq!(got(&near, &[jn(10 * H + 15 * M, 10 * H + 45 * M)]), vec![(9 * H + 55 * M, 11 * H), (10 * H + 15 * M, 10 * H + 45 * M)]);
        // three hours earlier out for ten minutes sooner there is not
        assert_eq!(got(&[jn(10 * H, 11 * H)], &[jn(7 * H, 10 * H + 50 * M)]), vec![(10 * H, 11 * H)]);
        // twenty minutes after the last bus and arriving two hours after it is not
        assert_eq!(got(&[jn(19 * H, 20 * H)], &[jn(19 * H + 20 * M, 22 * H)]), vec![(19 * H, 20 * H)]);
        // nothing within the longest walk: every journey with a longer one
        assert_eq!(got(&[], std::slice::from_ref(&walk)), times(&[walk]));
    }

    #[test]
    fn the_journeys_within_the_longest_walk_are_all_there() {
        // stop 1 is within the longest walk of the start and stop 2 of the end; 8 and 9 are beyond it
        let (far_a, far_e) = ([(8, 1500)], [(9, 1500)]);
        let jn = |from: StopIdx, dep: Secs, to: StopIdx, arr: Secs| Journey {
            dep,
            arr,
            transfers: 0,
            legs: vec![Leg::Access { to: from, dep, arr: dep + 600 }, Leg::Egress { from: to, dep: arr - 600, arr }],
        };
        let times = |js: &[Journey]| js.iter().map(|j| (j.dep, j.arr)).collect::<Vec<_>>();
        let asked = std::cell::RefCell::new(Vec::new());
        let run = |near: &[Journey], handicapped: &[Journey]| {
            asked.borrow_mut().clear();
            // (a via walked to from farther than 20 minutes)
            let far_via = |j: &Journey| j.legs.iter().any(|l| matches!(*l, Leg::ToVia { dep, arr, .. } if arr - dep > 1200));
            long_walk_search(&far_a, &far_e, &far_via, true, true, |wide| {
                asked.borrow_mut().push(wide);
                if wide { handicapped.to_vec() } else { near.to_vec() }
            })
        };
        // no journey through a far stop in the handicapped answer: that answer, and no second search
        let near = [jn(1, 9 * H + 25 * M, 2, 11 * H), jn(1, 9 * H + 55 * M, 2, 11 * H + 20 * M)];
        assert_eq!((run(&near, &near), asked.borrow().clone()), (near.to_vec(), vec![true]));
        // The 09:25 bus to the 10:30 train and the same train after a 25 minute walk to the far station, leaving at
        // 10:00: searched as leaving at 09:30, the walk beats the bus out of the handicapped answer. Against the
        // 09:55 journey, there at 11:20, it has only 25 minutes: it is not offered. Both journeys within the walk are.
        let handicapped = [jn(8, 9 * H + 30 * M, 2, 11 * H), near[1].clone()];
        assert_eq!((run(&near, &handicapped), asked.borrow().clone()), (near.to_vec(), vec![true, false]));
        // a walk from a far stop at the end, home at 00:10 (searched as 00:40) and not at five: offered, with the
        // times it has
        let bus = jn(1, 23 * H + 26 * M, 2, 29 * H + 26 * M);
        let got = run(std::slice::from_ref(&bus), &[jn(1, 22 * H + 26 * M, 9, 24 * H + 40 * M), bus.clone()]);
        assert_eq!(times(&got), vec![(22 * H + 26 * M, 24 * H + 10 * M), (23 * H + 26 * M, 29 * H + 26 * M)]);
        assert_eq!(got[0].legs[1], Leg::Egress { from: 9, dep: 24 * H + 30 * M, arr: 24 * H + 10 * M });
        // from a far stop at the start: leaving when it really does
        let got = run(&[], &[jn(8, 9 * H, 2, 11 * H)]);
        assert_eq!((got[0].dep, got[0].legs[0]), (9 * H + 30 * M, Leg::Access { to: 8, dep: 9 * H + 30 * M, arr: 9 * H + 10 * M }));
        // a via walked to from a stop beyond the longest walk: searched as it is, and offered where it is worth it
        let mut via = jn(1, 22 * H + 26 * M, 2, 24 * H + 40 * M);
        via.legs.insert(1, Leg::ToVia { via: 0, from: 3, dep: 23 * H, arr: 23 * H + 25 * M });
        let got = run(std::slice::from_ref(&bus), &[via.clone(), bus.clone()]);
        assert_eq!((times(&got), asked.borrow().clone()), (vec![(via.dep, via.arr), (bus.dep, bus.arr)], vec![true, false]));
    }

    #[test]
    fn the_journey_that_arrives_first_is_added_back() {
        // asked at 21:40: an overnight journey (22:12 → 06:35, three changes) and the first morning ones, quicker
        // with fewer changes. main's filter drops the overnight one as far slower with more changes.
        let all = vec![j(22 * H + 12 * M, 30 * H + 35 * M, 3), j(30 * H + 38 * M, 34 * H + 19 * M, 1), j(31 * H, 34 * H + 50 * M, 1)];
        let (shown, pages) = page(all.clone(), true);
        assert_eq!(shown, all);
        assert_eq!(pages, main_page(&all).1, "the pages are main's");
    }

    #[test]
    fn nothing_else_main_drops_is_kept() {
        // a slow one with more changes that does not arrive first: dropped, as on main
        let all = vec![j(7 * H + 50 * M, 11 * H, 2), j(8 * H, 9 * H, 0), j(8 * H + 10 * M, 12 * H, 2), j(9 * H, 10 * H, 0)];
        let (shown, pages) = page(all.clone(), true);
        assert_eq!((shown, pages), main_page(&all));
        // several arrive first and main keeps one of them: nothing is added
        let all = vec![j(3 * H, 6 * H + 21 * M, 2), j(5 * H, 6 * H + 21 * M, 1)];
        assert_eq!(page(all.clone(), true), main_page(&all));
        // several arrive first, main keeps none: one is added back, the one with the fewest changes
        let all = vec![j(H, 6 * H, 3), j(2 * H, 6 * H, 2), j(6 * H + 30 * M, 7 * H, 0)];
        assert_eq!(page(all.clone(), true).0, vec![j(2 * H, 6 * H, 2), j(6 * H + 30 * M, 7 * H, 0)]);
    }

    #[test]
    fn the_pages_are_mains_and_the_earlier_page_has_what_main_shows_there() {
        // leaving at 07:50: 08:00–11:00 with two changes (arrives first), 08:00:30–11:30 with one, 10:30–11:45 direct.
        // main shows the direct one and offers both others through `earlier`. Here: the direct one and the one
        // arriving first; the pages start where main's do, and the earlier page has both others.
        let x = j(8 * H, 11 * H, 2);
        let y = j(8 * H + 30, 11 * H + 30 * M, 1);
        let z = j(10 * H + 30 * M, 11 * H + 45 * M, 0);
        let all = vec![x.clone(), y.clone(), z.clone()];
        let (main_shown, main_pages) = main_page(&all);
        assert_eq!(main_shown, vec![z.clone()]);
        let (shown, pages) = page(all.clone(), true);
        assert_eq!(shown, vec![x.clone(), z.clone()]);
        assert_eq!(pages, main_pages);
        // main's earlier page: what leaves by a minute before the first it showed
        let earlier = before(&all, pages.unwrap().0 - 60);
        assert!(earlier.contains(&x) && earlier.contains(&y), "{earlier:?}");
    }

    #[test]
    fn asked_to_arrive_by_a_time_the_options_are_mains() {
        // arrive by 11:45, the same three journeys: main's direct one only, nothing added back
        let all = vec![j(8 * H, 11 * H, 2), j(8 * H + 30, 11 * H + 30 * M, 1), j(10 * H + 30 * M, 11 * H + 45 * M, 0)];
        assert_eq!(page(all.clone(), false), main_page(&all));
        assert_eq!(page(all.clone(), false).0, vec![j(10 * H + 30 * M, 11 * H + 45 * M, 0)]);
    }

    /// A change's walk: `secs` as the footpaths timed it, `drawn` as drawn, climbing `climb` metres.
    fn change(secs: i64, drawn: i64, climb: u32) -> model::WalkLeg {
        let pt = |name: &str| model::WalkPoint { name: name.into(), lat: 0.0, lon: 0.0, quay: None };
        model::WalkLeg {
            kind: "transfer", from: pt("A"), to: pt("B"), dep: 1000, arr: 1000 + secs, duration_s: secs, distance_m: 300, climb_m: climb,
            descent_m: 0, flatter: None, stairs_up: 0, stairs_down: 0, lifts: 0, escalators: 0, step_free: true, unmapped_level_changes: 0, closed_m: 0,
            slack_s: None, official_min_s: None, approximate: false, geometry: vec![], levels: vec![], steps: vec![], door: None,
            start_door: None, covered: vec![], approx_start: None, approx_end: None, network: None, no_step_free_door: false,
            unsure_end: false, drawn_s: Some(drawn),
        }
    }

    #[test]
    fn a_change_walks_round_the_hill_when_there_is_time() {
        // the quick way: 4 min, 20 m up; the flat way: 1 min 30 s longer, 4 m up
        let (quick, flat) = (change(240, 240, 20), change(240, 330, 4));
        // 7 min for walking: room for it, and a minute in hand
        let f = flatter_way(&quick, &flat, 420, 60, 5).unwrap();
        assert_eq!((f.extra_s, f.less_climb_m), (90, 16));
        let w = retimed(flat.clone(), quick.duration_s, f);
        assert_eq!((w.duration_s, w.arr), (330, 1330));
        assert!(w.flatter.is_some());
        // 6 min 29 s: not a minute in hand
        assert!(flatter_way(&quick, &flat, 389, 60, 5).is_none());
        // a walker who avoids hills needs no minute in hand
        assert!(flatter_way(&quick, &flat, 330, 0, 0).is_some());
        // only 3 m less uphill: not worth it
        assert!(flatter_way(&quick, &change(240, 300, 17), 900, 60, 5).is_none());
        // no path for the flat way
        let mut none = flat.clone();
        none.approximate = true;
        assert!(flatter_way(&quick, &none, 900, 60, 5).is_none());
    }

    #[test]
    fn a_walker_avoiding_hills_falls_back_to_the_normal_way() {
        // the normal way: 3 min 5 s, 20 m up; the flat way: 5 min 50 s, 2 m up
        let (quick, flat) = (change(185, 185, 20), change(185, 350, 2));
        // 6 min 30 s for walking: the flat way
        assert!(matches!(avoid_choice(&quick, &flat, 390, 30), AvoidChoice::Flatter(f) if f.extra_s == 165 && f.less_climb_m == 18));
        // 5 min: no room for it, the normal way
        assert_eq!(avoid_choice(&quick, &flat, 300, 30), AvoidChoice::Quicker);
        // the same way: as it is
        assert_eq!(avoid_choice(&quick, &change(185, 185, 20), 300, 30), AvoidChoice::AsItIs);
    }

    #[test]
    fn a_change_too_long_for_its_time_is_timed_as_drawn_unless_the_timetable_caps_it() {
        // footpath 2 min, the quickest walk drawn 4 min, 3 min 30 s between the rides: missed, as drawn
        let o = as_drawn(change(120, 240, 0), 210);
        assert_eq!((o.duration_s, o.arr), (240, 1240));
        // it fits: as timed
        assert_eq!(as_drawn(change(120, 200, 0), 210).duration_s, 120);
        // timed 9 min 54 s, the quickest drawn 9 min 14 s, 9 min 15 s between the rides: made, as drawn
        assert_eq!(as_drawn(change(594, 554, 0), 555).duration_s, 554);
        // a minimum change time: as the timetable says
        let mut capped = change(120, 240, 0);
        capped.official_min_s = Some(120);
        assert_eq!(as_drawn(capped, 210).duration_s, 120);
    }

    #[test]
    fn a_change_capped_by_its_minimum_time_keeps_the_cap() {
        // the timetable's minimum change time (2 min) caps a walk drawn at 9 min; the flat way is a minute longer
        let (quick, flat) = (change(120, 540, 15), change(120, 600, 2));
        let f = flatter_way(&quick, &flat, 700, 60, 5).unwrap();
        assert_eq!(retimed(flat.clone(), quick.duration_s, f).duration_s, 180);
        // 5 min for walking: the flat way fits as timed (3 min) but not as drawn (10 min): the quick way
        assert!(flatter_way(&quick, &flat, 300, 60, 5).is_none());
        // a flatter way drawn quicker than the quick one is not timed quicker than it
        let f = flatter_way(&quick, &change(120, 500, 2), 700, 60, 5).unwrap();
        assert_eq!(f.extra_s, 0);
    }

    #[test]
    fn after_4h_to_16h_fallback_merges_pareto_and_covers_final_second() {
        let d = time::from_unix(Moment::now().unix()).0;
        let pos_a = LatLon::from_deg(47.0, 7.0);
        let pos_b = LatLon::from_deg(47.2, 7.2);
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
        let trip = |pattern: PatternIdx, short_name: StrIdx, gtfs_id: StrIdx| Trip {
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
        // Trip 0 in 0..4h (07:30 -> 12:30, slow); Trip 1 in 4..16h (12:00 -> 12:20, dominates Trip 0);
        // Trip 2 at 13:00 -> 13:30; Trip 3 at exact 16h boundary (23:00:00 -> 23:20:00), testing `range()` final chunk end.
        tt.set_times(&[
            7 * H + 30 * M, 7 * H + 30 * M, 12 * H + 30 * M, 12 * H + 30 * M,
            12 * H, 12 * H, 12 * H + 20 * M, 12 * H + 20 * M,
            13 * H, 13 * H, 13 * H + 30 * M, 13 * H + 30 * M,
            23 * H, 23 * H, 23 * H + 20 * M, 23 * H + 20 * M,
        ]);
        let app = App::bare(tt);
        let at = Moment::try_from(time::to_unix(d, 7 * H)).unwrap();
        let pref = |id: &str| model::PlaceRef { id: Some(id.into()), ..Default::default() };
        let res = app.plan(&model::PlanRequest { from: Some(pref("st:stA")), to: pref("st:stB"), onboard: None, time: Some(at), arrive_by: false, page: None, options: Default::default(), via: Vec::new() }).unwrap();
        let deps: Vec<i64> = res.journeys.iter().map(|j| j.dep).collect();
        assert_eq!(
            deps,
            vec![time::to_unix(d, 12 * H), time::to_unix(d, 13 * H), time::to_unix(d, 23 * H)],
            "4..16h fallback must dominate slower 0..4h journey and include exact 16h boundary"
        );
    }
}
