//! gRPC / gRPC-Web service (`kante/proto/kante/v1/engine.proto`), wire helpers, validation, and `Finite` codec.

use crate::moment::Moment;
use crate::pb::{self, engine_server::Engine};
use crate::shares::{self, Shares};
use crate::state::App;
use crate::{formation, identify, liveapi};
use axum::http::StatusCode;
use kante_core::geo::{BBox, LatLon};
use kante_core::{time, *};
use std::pin::Pin;
use std::sync::Arc;
use tonic::{Request, Response, Status};

const MAX_REQUEST: usize = 64 * 1024;
const NIGHT_AFTER_S: i32 = 6 * 3600;
const TAG_LIMIT: usize = 40;
const TAG_RADIUS_M: u32 = 1_500;
const TAG_RADIUS_MAX_M: u32 = 25_000;
const MAX_TAGS: usize = 24;
const BUILD_COMMIT: Option<&str> = option_env!("KANTE_COMMIT");

pub mod wire {
    use crate::pb;
    use kante_core::geo::LatLon;
    use kante_core::{HillsPref, Mode, StairsPref};

    const MODES: [(pb::Mode, &str, Mode); 11] = [
        (pb::Mode::Rail, "rail", Mode::Rail), (pb::Mode::Tram, "tram", Mode::Tram),
        (pb::Mode::Bus, "bus", Mode::Bus), (pb::Mode::Metro, "metro", Mode::Metro),
        (pb::Mode::Boat, "boat", Mode::Boat), (pb::Mode::Funicular, "funicular", Mode::Funicular),
        (pb::Mode::Cableway, "cableway", Mode::Cableway), (pb::Mode::Rack, "rack", Mode::RackRail),
        (pb::Mode::Lift, "lift", Mode::Lift), (pb::Mode::OnDemand, "ondemand", Mode::OnDemand),
        (pb::Mode::Other, "other", Mode::Other),
    ];
    const STAIRS: [(pb::Stairs, &str, StairsPref); 3] = [
        (pb::Stairs::Ok, "ok", StairsPref::Ok),
        (pb::Stairs::Avoid, "avoid", StairsPref::Avoid),
        (pb::Stairs::Never, "never", StairsPref::Never),
    ];
    const HILLS: [(pb::Hills, &str, HillsPref); 3] = [
        (pb::Hills::Ignore, "ignore", HillsPref::Ignore),
        (pb::Hills::Normal, "normal", HillsPref::Normal),
        (pb::Hills::Avoid, "avoid", HillsPref::Avoid),
    ];

    #[derive(Clone, Debug)]
    pub struct PlanOptions {
        pub walk_speed: f32,
        pub stairs: StairsPref,
        pub escalators: bool,
        pub wheelchair: bool,
        pub hills: HillsPref,
        pub flatter_changes: bool,
        pub transfer_margin_s: i32,
        pub max_walk_min: f32,
        pub modes: u16,
        pub max_transfers: Option<u8>,
    }
    impl Default for PlanOptions {
        fn default() -> Self {
            Self {
                walk_speed: 1.3, stairs: StairsPref::Ok, escalators: true, wheelchair: false, hills: HillsPref::Normal,
                flatter_changes: true, transfer_margin_s: 0, max_walk_min: 20.0, modes: u16::MAX, max_transfers: None,
            }
        }
    }

    #[derive(Clone, Debug, Default)]
    pub struct PlaceRef {
        pub id: Option<String>,
        pub lat: Option<f64>,
        pub lon: Option<f64>,
        pub name: Option<String>,
        pub quay: Option<String>,
        pub exact: bool,
        pub heading: Option<f32>,
    }

    #[derive(Clone, Debug)]
    pub struct WalkOut {
        pub walk: pb::Walk,
        pub unsure_end: bool,
        pub drawn_s: Option<i64>,
    }

    pub fn ts(t: i64) -> u32 { t.clamp(0, i64::from(u32::MAX)) as u32 }
    pub fn secs(s: i64) -> i32 { s.clamp(i64::from(i32::MIN), i64::from(i32::MAX)) as i32 }
    pub fn e7(deg: f64) -> i32 { (deg * 1e7).round() as i32 }
    pub fn coord(p: [f64; 2]) -> pb::Coord { ll(p[1], p[0]) }
    pub fn ll(lat: f64, lon: f64) -> pb::Coord { pb::Coord { lat_e7: e7(lat), lon_e7: e7(lon) } }
    pub fn ll_of(p: LatLon) -> pb::Coord { pb::Coord { lat_e7: p.lat, lon_e7: p.lon } }

    impl pb::Coord {
        pub fn lat(self) -> f64 { f64::from(self.lat_e7) / 1e7 }
        pub fn lon(self) -> f64 { f64::from(self.lon_e7) / 1e7 }
        pub fn lat_lon(self) -> LatLon { LatLon { lat: self.lat_e7, lon: self.lon_e7 } }
    }

    pub fn polyline(pts: impl IntoIterator<Item = (i32, i32)>) -> String { kante_core::geo::polyline::encode(pts) }
    #[cfg(test)]
    pub fn path(v: &[[f64; 2]]) -> String { polyline(v.iter().map(|&[lon, lat]| (e7(lat), e7(lon)))) }
    pub fn path_ll(v: &[LatLon]) -> String { polyline(v.iter().map(|p| (p.lat, p.lon))) }
    pub fn mode(s: &str) -> pb::Mode { MODES.iter().find(|x| x.1 == s).map_or(pb::Mode::Unspecified, |x| x.0) }
    pub fn mode_word(m: pb::Mode) -> Option<&'static str> { MODES.iter().find(|x| x.0 == m).map(|x| x.1) }

    pub fn hop_way(path: Option<String>, straight: bool, s: Option<[f32; 2]>, m: Option<[f32; 3]>, len: Option<f32>) -> Option<pb::HopWay> {
        (path.is_some() || straight || s.is_some() || m.is_some()).then(|| pb::HopWay {
            path, straight, span: s.map(|[start, end]| pb::Span { start, end }),
            motion: m.map(|[accel, brake, cruise]| pb::Motion { accel, brake, cruise, len_m: len.unwrap_or(0.0) }),
        })
    }

    #[allow(clippy::too_many_arguments)]
    pub fn stop_call(
        seq: u16, quay: pb::Quay, aimed_arr: Option<i64>, aimed_dep: Option<i64>,
        arr_delay_s: Option<i32>, dep_delay_s: Option<i32>, planned_label: Option<String>,
        skipped: bool, on_request: bool, live: bool, occupancy: Option<(u8, u8)>,
    ) -> pb::StopCall {
        pb::StopCall {
            seq: seq.into(), quay: Some(quay),
            arr: aimed_arr.map(|a| ts(a + arr_delay_s.unwrap_or(0) as i64)),
            dep: aimed_dep.map(|d| ts(d + dep_delay_s.unwrap_or(0) as i64)),
            aimed_arr: aimed_arr.filter(|_| !live || arr_delay_s.is_some()).map(ts),
            aimed_dep: aimed_dep.filter(|_| !live || dep_delay_s.is_some()).map(ts),
            planned_label, skipped, on_request, live,
            occupancy: occupancy.map(|(first, second)| pb::Occupancy { first: first.into(), second: second.into() }),
        }
    }

    pub fn reach_via(s: &str) -> i32 {
        (match s {
            "station" => pb::ReachVia::Station, "point" => pb::ReachVia::Point,
            "door" => pb::ReachVia::Door, "line" => pb::ReachVia::Line, _ => pb::ReachVia::Unspecified,
        }) as i32
    }

    impl From<kante_search::PoiInfo> for pb::PoiInfo {
        fn from(i: kante_search::PoiInfo) -> Self {
            pb::PoiInfo {
                cuisine: i.cuisine, diet: i.diet, opening_hours: i.opening_hours, website: i.website, phone: i.phone,
                image: i.image, wikidata: i.wikidata, brand_wikidata: i.brand_wikidata, stars: i.stars, wheelchair: i.wheelchair, logo: i.logo,
            }
        }
    }

    impl From<pb::PlanOptions> for PlanOptions {
        fn from(o: pb::PlanOptions) -> Self {
            let d = PlanOptions::default();
            let mask = o.modes().fold(0u16, |a, m| a | MODES.iter().find(|x| x.0 == m).map_or(0, |x| x.2.bit()));
            PlanOptions {
                walk_speed: o.walk_speed.unwrap_or(d.walk_speed),
                stairs: STAIRS.iter().find(|x| x.0 == o.stairs()).map_or(d.stairs, |x| x.2),
                escalators: o.escalators.unwrap_or(d.escalators),
                wheelchair: o.wheelchair.unwrap_or(d.wheelchair),
                hills: HILLS.iter().find(|x| x.0 == o.hills()).map_or(d.hills, |x| x.2),
                flatter_changes: o.flatter_changes.unwrap_or(d.flatter_changes),
                transfer_margin_s: o.transfer_margin_s.unwrap_or(d.transfer_margin_s),
                max_walk_min: o.max_walk_min.unwrap_or(d.max_walk_min),
                modes: if mask == 0 { u16::MAX } else { mask },
                max_transfers: o.max_transfers.map(|n| n.min(u8::MAX as u32) as u8),
            }
        }
    }

    pub fn options(o: Option<&pb::PlanOptions>) -> PlanOptions { o.cloned().map(Into::into).unwrap_or_default() }

    impl From<pb::PlaceRef> for PlaceRef {
        fn from(r: pb::PlaceRef) -> Self {
            PlaceRef { id: r.id, lat: r.pos.map(pb::Coord::lat), lon: r.pos.map(pb::Coord::lon), name: r.name, quay: r.quay, exact: r.exact, heading: r.heading }
        }
    }

    fn number(v: f32) -> serde_json::Value {
        if v.fract() == 0.0 && v.abs() < 1e9 { (v as i64).into() } else { v.to_string().parse::<f64>().map_or(serde_json::Value::Null, Into::into) }
    }

    fn options_json(o: &pb::PlanOptions) -> serde_json::Map<String, serde_json::Value> {
        let mut m = serde_json::Map::new();
        let mut put = |k: &str, v: Option<serde_json::Value>| if let Some(v) = v { m.insert(k.to_string(), v); };
        put("walkSpeed", o.walk_speed.map(number));
        put("stairs", STAIRS.iter().find(|x| x.0 == o.stairs()).map(|x| x.1.into()));
        put("escalators", o.escalators.map(Into::into));
        put("wheelchair", o.wheelchair.map(Into::into));
        put("hills", HILLS.iter().find(|x| x.0 == o.hills()).map(|x| x.1.into()));
        put("flatterChanges", o.flatter_changes.map(Into::into));
        put("transferMarginS", o.transfer_margin_s.map(Into::into));
        put("maxWalkMin", o.max_walk_min.map(number));
        let modes: Vec<&str> = o.modes().filter_map(mode_word).collect();
        put("modes", (!modes.is_empty()).then(|| modes.into()));
        put("maxTransfers", o.max_transfers.map(|n| (n.min(u8::MAX as u32) as u8).into()));
        m
    }

    fn options_of(m: &serde_json::Map<String, serde_json::Value>) -> pb::PlanOptions {
        let f = |k: &str| m.get(k).and_then(serde_json::Value::as_f64);
        let b = |k: &str| m.get(k).and_then(serde_json::Value::as_bool);
        let s = |k: &str| m.get(k).and_then(serde_json::Value::as_str).unwrap_or("");
        let modes = m.get("modes").and_then(serde_json::Value::as_array).into_iter().flatten()
            .filter_map(|v| v.as_str()).map(|x| mode(x) as i32).filter(|&x| x != 0).collect();
        pb::PlanOptions {
            walk_speed: f("walkSpeed").map(|v| v as f32),
            stairs: STAIRS.iter().find(|x| x.1 == s("stairs")).map_or(pb::Stairs::Unspecified, |x| x.0) as i32,
            escalators: b("escalators"), wheelchair: b("wheelchair"),
            hills: HILLS.iter().find(|x| x.1 == s("hills")).map_or(pb::Hills::Unspecified, |x| x.0) as i32,
            flatter_changes: b("flatterChanges"), transfer_margin_s: f("transferMarginS").map(|v| v as i32),
            max_walk_min: f("maxWalkMin").map(|v| v as f32), modes, max_transfers: f("maxTransfers").map(|v| v.max(0.0) as u32),
        }
    }

    impl From<crate::shares::Shared> for pb::SharedJourney {
        fn from(s: crate::shares::Shared) -> Self {
            let end = |e: crate::shares::End| Some(pb::ShareEnd { title: e.title, subtitle: e.subtitle, pos: Some(coord(e.lng_lat)), kante_id: e.kante_id });
            let mode = match s.mode.as_str() { "dep" => pb::TimeMode::Depart, "arr" => pb::TimeMode::Arrive, _ => pb::TimeMode::Unspecified };
            pb::SharedJourney {
                from: end(s.from), to: end(s.to), mode: mode as i32, at: ts(s.at),
                rides: s.rides, description: s.description, options: s.options.as_ref().map(options_of), core: s.core,
                via: s.via.and_then(end), via_stay_s: s.via_stay_s.unwrap_or(0),
            }
        }
    }

    impl TryFrom<pb::SharedJourney> for crate::shares::Shared {
        type Error = String;
        fn try_from(s: pb::SharedJourney) -> Result<Self, String> {
            let end = |e: Option<pb::ShareEnd>, name: &str| -> Result<crate::shares::End, String> {
                let e = e.ok_or_else(|| format!("{name} is required"))?;
                let p = e.pos.ok_or_else(|| format!("{name}.pos is required"))?;
                Ok(crate::shares::End { title: e.title, subtitle: e.subtitle, lng_lat: [p.lon(), p.lat()], kante_id: e.kante_id })
            };
            let mode = match s.mode() { pb::TimeMode::Depart => "dep", pb::TimeMode::Arrive => "arr", pb::TimeMode::Unspecified => "" };
            Ok(crate::shares::Shared {
                from: end(s.from, "from")?, to: end(s.to, "to")?, mode: mode.into(), at: i64::from(s.at),
                rides: s.rides, description: s.description, options: s.options.as_ref().map(options_json), core: s.core,
                via: s.via.map(|v| end(Some(v), "via")).transpose()?, via_stay_s: (s.via_stay_s > 0).then_some(s.via_stay_s),
            })
        }
    }
}

fn valid_lat(lat: f64) -> bool { lat.is_finite() && (-85.0..=85.0).contains(&lat) }
fn coord_of(c: pb::Coord) -> Option<LatLon> {
    let (lat, lon) = (c.lat(), c.lon());
    (valid_lat(lat) && lon.is_finite() && (-180.0..=180.0).contains(&lon)).then(|| LatLon::from_deg(lat, lon))
}
fn middle(b: &BBox) -> LatLon {
    LatLon { lat: ((b.min.lat as i64 + b.max.lat as i64) / 2) as i32, lon: ((b.min.lon as i64 + b.max.lon as i64) / 2) as i32 }
}
fn release() -> Option<String> {
    static RELEASE: std::sync::OnceLock<Option<String>> = std::sync::OnceLock::new();
    RELEASE.get_or_init(|| std::env::current_exe().ok()?.parent()?.file_name()?.to_str().map(str::to_string)).clone()
}

pub fn features(app: &App) -> Vec<&'static str> {
    let mut f = vec![
        "match", "due", "stream", "extras", "gtfs-rt", "identify", "quay-sloid", "hills", "formation", "formation-stops", "departures-top-up", "via", "via_place",
    ];
    let sources = app.search.as_ref().map_or(&[][..], |s| s.sources());
    let has = |name: &str| sources.iter().any(|s| s == name);
    for (on, name) in [
        (app.occupancy.read().loaded(), "occupancy"), (app.walks_abroad, "walks-abroad"),
        (app.search.as_ref().is_some_and(|s| s.has_tags()) && has("liechtenstein"), "search-tags"),
        (app.search.as_ref().is_some_and(|s| s.has_tags()) && has("liechtenstein"), "reverse-poi"),
        (has("register"), "search-register"), (has("names") && has("localities"), "search-names"), (has("pictures"), "search-pictures"),
    ] {
        if on { f.push(name); }
    }
    f
}

pub fn onboard_of(app: &App, ob: &pb::OnboardRef) -> Result<(TripIdx, time::Date), Status> {
    let s = ob.service_date.as_bytes();
    let well_formed = match s.len() {
        8 => s.iter().all(u8::is_ascii_digit),
        10 => s.iter().enumerate().all(|(i, c)| if i == 4 || i == 7 { *c == b'-' } else { c.is_ascii_digit() }),
        _ => false,
    };
    let date = time::parse_date(&ob.service_date).filter(|_| well_formed).ok_or_else(|| Status::invalid_argument("serviceDate must be YYYY-MM-DD"))?;
    Moment::try_from(i64::from(date) * 86_400 + 43_200).map_err(|e| Status::invalid_argument(e.to_string()))?;
    let trip = app.router.find_trip(&ob.trip_id).ok_or_else(|| Status::not_found("unknown trip"))?;
    if !app.tt.trip_active(trip, date) { return Err(Status::not_found("the trip does not run on that date")); }
    Ok((trip, date))
}

fn bbox_of(b: Option<pb::BBox>) -> Result<BBox, Status> {
    let Some(pb::BBox { south_west: Some(sw), north_east: Some(ne) }) = b else {
        return Err(Status::invalid_argument("bbox must be west,south,east,north"));
    };
    let (w, s, e, n) = (sw.lon(), sw.lat(), ne.lon(), ne.lat());
    if w > e || s > n || ![w, s, e, n].iter().all(|x| x.is_finite()) || !valid_lat(s) || !valid_lat(n) || w < -180.0 || e > 180.0 {
        return Err(Status::invalid_argument("bbox must be west,south,east,north"));
    }
    Ok(BBox::from_deg(s, w, n, e))
}

fn vehicle_box(b: Option<pb::BBox>) -> Result<BBox, Status> {
    let bbox = bbox_of(b)?;
    (bbox.min.dist_m(&bbox.max) <= 120_000.0).then_some(bbox).ok_or_else(|| Status::invalid_argument("bbox too large"))
}

fn fallback_station_search(app: &App, q: &str, near: Option<LatLon>, limit: usize) -> Vec<pb::Place> {
    let q = text::normalize(q);
    if q.is_empty() { return vec![]; }
    let tokens: Vec<&str> = q.split(' ').collect();
    let mut hits: Vec<(f32, u32)> = app.station_norm.iter().enumerate()
        .filter(|(_, name)| tokens.iter().all(|t| name.split(' ').any(|w| w.starts_with(t))))
        .map(|(i, name)| {
            let st = &app.tt.stations[i];
            let mut score = (st.weight as f32 + 1.0).ln() + if name == &q { 6.0 } else if name.starts_with(&q) { 3.0 } else { 0.0 };
            if let Some(n) = near { score += 3.0 / (1.0 + st.pos.dist_m(&n) / 3000.0); }
            (score, i as u32)
        }).collect();
    hits.sort_by(|a, b| b.0.total_cmp(&a.0));
    hits.truncate(limit);
    hits.into_iter().map(|(_, i)| {
        let mut p = app.station_place(i);
        p.dist_m = near.map(|n| n.dist_m(&app.tt.stations[i as usize].pos) as u32);
        p
    }).collect()
}

fn board_of(app: &App, station: Option<&str>, quay: Option<&str>) -> Result<(StationIdx, Vec<StopIdx>), Status> {
    if let Some(q) = quay {
        let stops = app.quays_of(q);
        let first = *stops.first().ok_or_else(|| Status::invalid_argument("unknown quay"))?;
        Ok((app.stop_station(first), stops))
    } else if let Some(id) = station {
        let st = app.station_ids.get(id).copied().or_else(|| liveapi::station_of(app, id)).ok_or_else(|| Status::invalid_argument("unknown station"))?;
        Ok((st, app.tt.stations[st as usize].stops.clone()))
    } else {
        Err(Status::invalid_argument("station or quay is required"))
    }
}

fn board(app: &App, is_station: bool, time: Option<Moment>, limit: Option<usize>, top_up: Option<usize>, (station, stops): (StationIdx, Vec<StopIdx>)) -> pb::DeparturesResponse {
    let (tt, at) = (&app.tt, time.unwrap_or_else(Moment::now));
    let ((date, secs), live_arc, limit) = (at.service_time(), app.live_view(), limit.unwrap_or(40).clamp(1, 200));
    let live = live_arc.as_deref();
    let mut departures: Vec<pb::Departure> = app.router.departures(&stops, date, secs, limit, live).iter().map(|e| {
        let (t, tl) = (&tt.trips[e.trip as usize], live.and_then(|l| l.trip(e.date, e.trip)));
        let actual = tl.map(|l| l.quay_at(e.pos as usize)).filter(|&q| q != NONE && q != e.stop);
        let (number, next) = (tt.str(t.short_name), tt.pattern_stops(t.pattern).get(e.pos as usize + 1).copied());
        pb::Departure {
            line: Some(app.line_badge(e.trip)), headsign: tt.str(t.headsign).to_string(),
            number: (!number.is_empty()).then(|| number.to_string()), trip_id: tt.trip_gtfs_id(e.trip).to_string(),
            service_date: time::fmt_date(e.date), seq: e.pos.into(),
            dep: wire::ts(time::to_unix(date, if tl.is_some() { e.live_dep } else { e.dep })),
            aimed_dep: Some(wire::ts(time::to_unix(date, e.dep))), live: tl.is_some(), cancelled: e.cancelled,
            quay_id: tt.stops[actual.unwrap_or(e.stop) as usize].gtfs_id.clone(),
            planned_label: actual.map(|_| tt.stops[e.stop as usize].label.clone()),
            towards: next.map(|n| app.stop_name(n).to_string()),
            bearing: next.map(|n| tt.stops[e.stop as usize].pos.bearing_deg(&tt.stops[n as usize].pos).round()),
            headway_s: (t.flags & TRIP_FREQUENCY != 0).then_some(u32::from(t.headway_s)),
        }
    }).collect();
    if let Some(l) = live.filter(|l| !l.extras().is_empty()) {
        let from = time::to_unix(date, secs);
        let until = if departures.len() >= limit { departures.last().map_or(from, |d| i64::from(d.dep)) } else { from + 7200 };
        departures.extend(liveapi::extra_departures(app, l, &stops, from, until));
        departures.sort_by_key(|d| d.dep);
    }
    let quays: Vec<pb::Quay> = tt.stations[station as usize].stops.iter().map(|&s| app.quay(s)).collect();
    let mut top_ups = Vec::new();
    if let (Some(n), true) = (top_up.map(|n| n.clamp(1, 10)), is_station) {
        let key = |d: &pb::Departure| (d.trip_id.clone(), d.service_date.clone(), d.seq);
        let have: std::collections::HashSet<_> = departures.iter().map(key).collect();
        for q in &quays {
            if departures.iter().filter(|d| !d.cancelled && d.quay_id == q.id).count() >= n {
                continue;
            }
            if let Ok(here) = board_of(app, None, Some(&q.id)) {
                let own = board(app, false, Some(at), Some(n), None, here).departures.into_iter().filter(|d| !have.contains(&key(d))).collect();
                top_ups.push(pb::QuayDepartures { quay_id: q.id.clone(), departures: own });
            }
        }
    }
    pb::DeparturesResponse { station: Some(app.station_place(station)), quays, departures, realtime: live.is_some(), top_ups }
}

fn trip_of(app: &App, id: String, date: &str, t: Option<Moment>) -> Result<pb::Trip, Status> {
    let (tt, now, live_arc) = (&app.tt, t.unwrap_or_else(Moment::now).unix(), app.live_view());
    let date = time::parse_date(date).ok_or_else(|| Status::invalid_argument("date must be YYYY-MM-DD"))?;
    let (trip_id, service_date, line, headsign, number, calls, run, live, cancelled, headway_s, extra) = if id.starts_with("extra:") {
        let x = live_arc.as_deref().and_then(|l| l.extra(&id)).filter(|x| x.date == date)
            .ok_or_else(|| Status::not_found("unknown or expired extra journey"))?;
        let run = liveapi::Run::of_extra(x);
        let calls = run.calls.iter().enumerate().map(|(i, c)| {
            let xc = &x.calls[i];
            wire::stop_call(
                i as u16, app.quay(c.stop), c.arr.map(|a| xc.aimed_arr.unwrap_or(a)), c.dep.map(|d| xc.aimed_dep.unwrap_or(d)),
                c.arr.zip(xc.aimed_arr).map(|(a, s)| (a - s) as i32), c.dep.zip(xc.aimed_dep).map(|(d, s)| (d - s) as i32),
                None, c.skipped, false, true, None,
            )
        }).collect::<Vec<_>>();
        let live = if x.observed_pos >= 0 { pb::LiveState::Observed } else { pb::LiveState::Predicted };
        (x.id.clone(), time::fmt_date(x.date), liveapi::extra_badge(x), x.headsign.clone(), None, calls, run, live, x.cancelled, None, true)
    } else {
        let trip = app.router.find_trip(&id).ok_or_else(|| Status::not_found("unknown trip"))?;
        if !tt.trip_active(trip, date) {
            return Err(Status::not_found("the trip does not run on that date"));
        }
        let tl = live_arc.as_deref().and_then(|l| l.trip(date, trip));
        let (run, tr) = (liveapi::Run::of_trip(app, trip, date, tl), &tt.trips[trip as usize]);
        let calls: Vec<_> = (0..tt.pattern_stops(tr.pattern).len()).map(|pos| app.stop_call(trip, date, pos, tl)).collect();
        let number = tt.str(tr.short_name);
        (
            id, time::fmt_date(date), app.line_badge(trip), tt.str(tr.headsign).to_string(),
            (!number.is_empty()).then(|| number.to_string()), calls, run, App::live_state_pb(tl),
            tl.is_some_and(|l| l.cancelled), (tr.flags & TRIP_FREQUENCY != 0).then_some(u32::from(tr.headway_s)), false,
        )
    };
    let geometry = wire::polyline(calls.iter().filter_map(|c| c.quay.as_ref()?.pos).map(|p| (p.lat_e7, p.lon_e7)));
    let (path, path_at, straight_hops) = liveapi::run_path(app, &run, 0, calls.len().saturating_sub(1)).unwrap_or_default();
    Ok(pb::Trip {
        trip_id, service_date, line: Some(line), headsign, number, calls, geometry, path, path_at, straight_hops,
        live: live as i32, cancelled, headway_s, live_info: Some(liveapi::live_info(&run.facts, liveapi::feed_age(app), now)),
        position: liveapi::position(app, &run, now), extra,
    })
}

pub struct Service { app: Arc<App>, shares: Arc<Shares> }

pub fn service(app: Arc<App>, shares: Arc<Shares>) -> pb::engine_server::EngineServer<Service> {
    pb::engine_server::EngineServer::new(Service { app, shares }).max_decoding_message_size(MAX_REQUEST)
}

pub fn status_of(status: StatusCode, msg: impl Into<String>) -> Status {
    let msg = msg.into();
    match status.as_u16() {
        400 | 413 | 422 => Status::invalid_argument(msg),
        404 | 410 => Status::not_found(msg),
        429 | 507 => Status::resource_exhausted(msg),
        502..=504 => Status::unavailable(msg),
        _ => Status::internal(msg),
    }
}

fn at(t: u32) -> Result<Moment, Status> { Moment::try_from(i64::from(t)).map_err(|e| Status::invalid_argument(e.to_string())) }
fn at_opt(t: Option<u32>) -> Result<Option<Moment>, Status> { t.map(at).transpose() }
async fn heavy_ok<T: Send + 'static>(slots: &Arc<tokio::sync::Semaphore>, f: impl FnOnce() -> T + Send + 'static) -> Result<Response<T>, Status> {
    liveapi::run_heavy(slots, f).await.map(Response::new).ok_or_else(|| Status::unavailable("try again"))
}
async fn heavy_res<T: Send + 'static>(slots: &Arc<tokio::sync::Semaphore>, f: impl FnOnce() -> Result<T, String> + Send + 'static) -> Result<Response<T>, Status> {
    liveapi::run_heavy(slots, f).await.ok_or_else(|| Status::internal("the request failed"))?.map(Response::new).map_err(Status::invalid_argument)
}

fn in_timetable(tt: &Timetable, t: Moment) -> Result<(), Status> {
    let (day, secs) = t.service_time();
    if day < tt.start_date || day > tt.end_date() + 1 || (day == tt.end_date() + 1 && secs >= NIGHT_AFTER_S) {
        let (from, to, day) = (time::fmt_date(tt.start_date), time::fmt_date(tt.end_date()), time::fmt_date(day));
        return Err(Status::out_of_range(format!("no timetable for {day}: it runs from {from} to {to}")));
    }
    Ok(())
}

pub trait Finite { fn finite(&mut self) {} }
fn finite(v: &mut Option<f32>) { if v.is_some_and(|v| !v.is_finite()) { *v = None; } }
impl<T: Finite> Finite for Option<T> { fn finite(&mut self) { if let Some(t) = self { t.finite(); } } }
macro_rules! impl_finite {
    (none: $($t:ident),*) => { $(impl Finite for pb::$t {})* };
    ($($t:ident { $(f: [$($f:ident),*])? $(n: [$($n:ident),*])? })*) => {
        $(impl Finite for pb::$t {
            fn finite(&mut self) {
                $($(finite(&mut self.$f);)*)?
                $($(self.$n.finite();)*)?
            }
        })*
    };
}
impl_finite!(
    none: MetaRequest, SearchRequest, ReverseRequest, DeparturesRequest, TripRequest,
    FormationRequest, VehiclesRequest, StreamVehiclesRequest, MatchRequest, GetShareRequest
);
impl_finite! {
    PlanOptions { f: [walk_speed, max_walk_min] }
    PlaceRef { f: [heading] }
    WalkRequest { f: [limit_s] n: [from, to, options] }
    ReachRequest { n: [from, options] }
    DueRequest { f: [radius] }
    IdentifyRequest { f: [bearing, radius] }
    SharedJourney { n: [options] }
}
impl Finite for pb::PlanRequest {
    fn finite(&mut self) {
        if let Some(pb::plan_request::Start::From(f)) = &mut self.start { f.finite(); }
        self.to.finite();
        for v in &mut self.via { v.place.finite(); }
        self.options.finite();
    }
}

pub struct Codec<T, U>(tonic_prost::ProstCodec<T, U>);
impl<T, U> Default for Codec<T, U> { fn default() -> Self { Codec(tonic_prost::ProstCodec::default()) } }
impl<T: prost::Message + Send + 'static, U: prost::Message + Default + Finite + Send + 'static> tonic::codec::Codec for Codec<T, U> {
    type Encode = T;
    type Decode = U;
    type Encoder = tonic_prost::ProstEncoder<T>;
    type Decoder = Decoder<U>;
    fn encoder(&mut self) -> Self::Encoder { self.0.encoder() }
    fn decoder(&mut self) -> Self::Decoder { Decoder(self.0.decoder()) }
}

pub struct Decoder<U>(tonic_prost::ProstDecoder<U>);
impl<U: prost::Message + Default + Finite> tonic::codec::Decoder for Decoder<U> {
    type Item = U;
    type Error = Status;
    fn decode(&mut self, buf: &mut tonic::codec::DecodeBuf<'_>) -> Result<Option<U>, Status> {
        Ok(self.0.decode(buf)?.map(|mut m| {
            m.finite();
            m
        }))
    }
    fn buffer_settings(&self) -> tonic::codec::BufferSettings { self.0.buffer_settings() }
}

type VehicleStream = Pin<Box<dyn futures_util::Stream<Item = Result<pb::VehiclesResponse, Status>> + Send>>;

#[tonic::async_trait]
impl Engine for Service {
    async fn get_meta(&self, _: Request<pb::MetaRequest>) -> Result<Response<pb::Meta>, Status> {
        let (tt, b) = (&self.app.tt, &self.app.walk_bbox);
        Ok(Response::new(pb::Meta {
            feed_version: tt.feed_version.clone(),
            valid_from: time::fmt_date(tt.start_date), valid_to: time::fmt_date(tt.end_date()),
            walk_bbox: Some(pb::BBox { south_west: Some(wire::ll_of(b.min)), north_east: Some(wire::ll_of(b.max)) }),
            realtime: Some(self.app.live.read().meta.clone()),
            features: features(&self.app).into_iter().map(str::to_string).collect(),
            counts: Some(pb::Counts {
                stations: tt.stations.len() as u32, quays: tt.stops.len() as u32, trips: tt.trips.len() as u32,
                walk_edges: self.app.walk.as_ref().map_or(0, |w| w.graph().edges.len() as u32),
                doors: self.app.doors.as_ref().map_or(0, |d| d.doors.doors.len() as u32),
                register_doors: self.app.doors.as_ref().map_or(0, |d| d.register_doors as u32),
                sloped_edges: self.app.walk.as_ref().map_or(0, |w| w.graph().slopes.sloped_count() as u32),
            }),
            attribution: vec![
                "Timetable and real-time data: opentransportdata.swiss".into(),
                "Walking network: © OpenStreetMap contributors (ODbL)".into(),
                "Base map and heights: © swisstopo".into(),
            ],
            commit: BUILD_COMMIT.map(str::to_string), release: release(),
        }))
    }

    async fn search(&self, r: Request<pb::SearchRequest>) -> Result<Response<pb::SearchResponse>, Status> {
        let r = r.into_inner();
        let (within, near) = (r.within.map(|b| bbox_of(Some(b))).transpose()?, r.near.and_then(coord_of));
        if !r.tags.is_empty() {
            let idx = self.app.search.as_ref().filter(|s| s.has_tags())
                .ok_or_else(|| Status::invalid_argument("this engine's search index has no places by kind (no \"search-tags\" in its features)"))?;
            if r.tags.len() > MAX_TAGS { return Err(Status::invalid_argument(format!("at most {MAX_TAGS} tags"))); }
            let tags: Vec<&str> = r.tags.iter().map(String::as_str).map(str::trim).collect();
            if let Some(t) = tags.iter().find(|t| t.len() > 80 || t.split_once(':').is_none_or(|(k, v)| k.is_empty() || v.is_empty())) {
                return Err(Status::invalid_argument(format!("a tag is key:value (\"amenity:pharmacy\"), not {t:?}")));
            }
            let from = near.or_else(|| within.as_ref().map(middle)).ok_or_else(|| Status::invalid_argument("a search by tags needs near or within"))?;
            let (limit, radius, named) = (
                r.limit.map_or(10, |n| n as usize).clamp(1, TAG_LIMIT),
                r.radius_m.unwrap_or(TAG_RADIUS_M).clamp(1, TAG_RADIUS_MAX_M) as f32,
                r.named.unwrap_or(0).min(TAG_LIMIT as u32) as usize,
            );
            let results = idx.search_tags_named(&tags, &r.q, from, within, radius, limit, named).iter().map(|h| self.app.hit_place(h, near)).collect();
            return Ok(Response::new(pb::SearchResponse { results }));
        }
        let limit = r.limit.map_or(10, |n| n as usize).clamp(1, 30);
        let results = match (&self.app.search, within) {
            (Some(idx), Some(b)) => idx.search_within(&r.q, Some(near.unwrap_or_else(|| middle(&b))), Some(b), limit).iter()
                .filter(|h| b.contains(&h.pos)).map(|h| self.app.hit_place(h, near)).collect(),
            (Some(idx), None) => idx.search(&r.q, near, limit).iter().map(|h| self.app.hit_place(h, near)).collect(),
            (None, within) => {
                let mut res = fallback_station_search(&self.app, &r.q, near, if within.is_some() { 150 } else { limit });
                if let Some(b) = within {
                    res.retain(|pl| pl.pos.is_some_and(|p| b.contains(&p.lat_lon())));
                    res.truncate(limit);
                }
                res
            }
        };
        Ok(Response::new(pb::SearchResponse { results }))
    }

    async fn reverse(&self, r: Request<pb::ReverseRequest>) -> Result<Response<pb::Place>, Status> {
        let pos = r.into_inner().pos.ok_or_else(|| Status::invalid_argument("pos is required"))?;
        if coord_of(pos).is_none() { return Err(Status::invalid_argument("pos is not a coordinate")); }
        let (mut end, dist) = self.app.pinned(pos.lat(), pos.lon(), None).map_err(Status::invalid_argument)?;
        end.place.dist_m = dist;
        Ok(Response::new(end.place))
    }

    async fn plan(&self, r: Request<pb::PlanRequest>) -> Result<Response<pb::PlanResponse>, Status> {
        let req = r.into_inner();
        if !req.continuation.is_empty() && (!matches!(req.start, Some(pb::plan_request::Start::Onboard(_))) || req.continuation.len() > 64) {
            return Err(Status::invalid_argument("continuation requires an onboard start and at most 64 legs"));
        }
        let stays: u64 = req.via.iter().map(|v| u64::from(v.stay_s)).sum();
        if req.via.len() > kante_raptor::MAX_VIA
            || req.via.iter().any(|v| v.place.is_none() && !v.station.starts_with("st:"))
            || stays > u64::from(crate::plan::MAX_VIA_STAY_S)
        {
            return Err(Status::invalid_argument(format!(
                "via: at most {} places (a place, or a station st:…), stayed at for at most {} s together",
                kante_raptor::MAX_VIA, crate::plan::MAX_VIA_STAY_S
            )));
        }
        let time = at_opt(req.time)?;
        let page = req.page.as_deref().map(crate::plan::Page::parse).transpose().map_err(Status::invalid_argument)?;
        if let Some(pb::plan_request::Start::Onboard(ob)) = &req.start {
            onboard_of(&self.app, ob)?;
        } else if page.is_none() {
            in_timetable(&self.app.tt, time.unwrap_or_else(Moment::now))?;
        }
        let a = self.app.clone();
        heavy_res(&self.app.plan_slots, move || a.plan(&req, time, page)).await
    }

    async fn plan_walk(&self, r: Request<pb::WalkRequest>) -> Result<Response<pb::Walk>, Status> {
        let req = r.into_inner();
        let (time, a) = (at_opt(req.time)?, self.app.clone());
        heavy_res(&self.app.plan_slots, move || a.walk_direct(&req, time)).await
    }

    async fn reach(&self, r: Request<pb::ReachRequest>) -> Result<Response<pb::ReachResponse>, Status> {
        let r = r.into_inner();
        let (from, options): (wire::PlaceRef, wire::PlanOptions) = (r.from.map(Into::into).unwrap_or_default(), wire::options(r.options.as_ref()));
        let a = self.app.clone();
        heavy_res(&self.app.plan_slots, move || {
            let (profile, ep) = (crate::plan::profile_from(&options), a.resolve(&from)?);
            let reach = a.reach(&ep, &profile, (options.max_walk_min.clamp(1.0, 90.0) * 60.0) as time::Secs, false);
            let stops = reach.stops.iter().map(|&(s, secs)| pb::ReachStop {
                quay_id: a.tt.stops[s as usize].gtfs_id.clone(), secs, via: wire::reach_via(reach.via.get(&s).copied().unwrap_or("")),
            }).collect();
            Ok(pb::ReachResponse { stops })
        }).await
    }

    async fn departures(&self, r: Request<pb::DeparturesRequest>) -> Result<Response<pb::DeparturesResponse>, Status> {
        use pb::departures_request::At;
        let r = r.into_inner();
        let (station, quay) = match r.at { Some(At::Station(s)) => (Some(s), None), Some(At::Quay(q)) => (None, Some(q)), None => (None, None) };
        let (time, limit, top_up) = (at_opt(r.time)?, r.limit.map(|n| n as usize), r.top_up.map(|n| n as usize));
        let (at_st, a, is_station) = (board_of(&self.app, station.as_deref(), quay.as_deref())?, self.app.clone(), station.is_some());
        heavy_ok(&self.app.due_slots, move || board(&a, is_station, time, limit, top_up, at_st)).await
    }

    async fn get_trip(&self, r: Request<pb::TripRequest>) -> Result<Response<pb::Trip>, Status> {
        let r = r.into_inner();
        trip_of(&self.app, r.id, &r.date, at_opt(r.t)?).map(Response::new)
    }

    async fn get_formation(&self, r: Request<pb::FormationRequest>) -> Result<Response<pb::Formation>, Status> {
        let r = r.into_inner();
        match formation::fetch(self.app.clone(), &r.evu, &r.date, &r.train).await {
            Ok(k) if k.status == StatusCode::OK => k.formation.as_deref().cloned().map(Response::new)
                .ok_or_else(|| Status::unavailable("the Train Formation Service's answer is not JSON")),
            Ok(_) => Err(Status::not_found("no formation for this train")),
            Err((StatusCode::SERVICE_UNAVAILABLE, msg)) => Err(Status::failed_precondition(msg)),
            Err((status, msg)) => Err(status_of(status, msg)),
        }
    }

    async fn vehicles(&self, r: Request<pb::VehiclesRequest>) -> Result<Response<pb::VehiclesResponse>, Status> {
        let r = r.into_inner();
        let (bbox, t, a) = (vehicle_box(r.bbox)?, at_opt(r.t)?.unwrap_or_else(Moment::now).unix(), self.app.clone());
        heavy_ok(&self.app.heavy, move || liveapi::vehicles(&a, &bbox, t)).await
    }

    type StreamVehiclesStream = VehicleStream;

    async fn stream_vehicles(&self, r: Request<pb::StreamVehiclesRequest>) -> Result<Response<VehicleStream>, Status> {
        use futures_util::StreamExt;
        let bbox = vehicle_box(r.into_inner().bbox)?;
        let slot = liveapi::StreamSlot::take(&self.app).ok_or_else(|| Status::resource_exhausted("too many open streams; ask Vehicles"))?;
        let mut res = Response::new(Box::pin(liveapi::stream(self.app.clone(), bbox, slot).map(Ok)) as VehicleStream);
        res.metadata_mut().insert("x-accel-buffering", tonic::metadata::MetadataValue::from_static("no"));
        Ok(res)
    }

    async fn due(&self, r: Request<pb::DueRequest>) -> Result<Response<pb::DueResponse>, Status> {
        use pb::due_request::At;
        let r = r.into_inner();
        let t = at_opt(r.t)?.unwrap_or_else(Moment::now).unix();
        let stops = match r.at {
            Some(At::Quay(q)) => Some(self.app.quays_of(&q)).filter(|s| !s.is_empty()).ok_or_else(|| Status::invalid_argument("unknown quay"))?,
            Some(At::Station(id)) => self.app.tt.stations[liveapi::station_of(&self.app, &id).ok_or_else(|| Status::invalid_argument("unknown station"))? as usize].stops.clone(),
            Some(At::Near(c)) => {
                let here = coord_of(c).ok_or_else(|| Status::invalid_argument("lat/lon out of range"))?;
                let rad = r.radius.filter(|x| x.is_finite()).unwrap_or(150.0).clamp(10.0, 400.0);
                let mut v = Vec::new();
                self.app.stop_grid.around(here, rad, |s| if self.app.tt.stops[s as usize].pos.dist_m(&here) <= rad { v.push(s); });
                v
            }
            None => return Err(Status::invalid_argument("quay, station or lat+lon is required")),
        };
        let to = r.to.as_deref().map(|id| liveapi::station_of(&self.app, id).ok_or_else(|| Status::invalid_argument("unknown station in to"))).transpose()?;
        let q = liveapi::DueQuery {
            stops, t, before: r.before.map_or(120, i64::from).clamp(0, 3600),
            after: r.after.map_or(900, i64::from).clamp(0, 7200), limit: r.limit.map_or(30, |n| n as usize).clamp(1, 200), to,
        };
        let a = self.app.clone();
        heavy_ok(&self.app.due_slots, move || liveapi::due(&a, &q)).await
    }

    async fn identify(&self, r: Request<pb::IdentifyRequest>) -> Result<Response<pb::IdentifyResponse>, Status> {
        let r = r.into_inner();
        let pos = coord_of(r.pos.ok_or_else(|| Status::invalid_argument("pos is required"))?).ok_or_else(|| Status::invalid_argument("lat/lon out of range"))?;
        if r.line.len() > 40 || r.headsign.len() > 200 { return Err(Status::invalid_argument("line or headsign too long")); }
        let stops = r.quay.as_deref().map(|q| Some(self.app.quays_of(q)).filter(|s| !s.is_empty()).ok_or_else(|| Status::invalid_argument("unknown quay"))).transpose()?;
        let q = identify::IdentifyQuery {
            pos, t: at_opt(r.t)?.unwrap_or_else(Moment::now).unix(), line: r.line, headsign: r.headsign,
            bearing: r.bearing.filter(|b| b.is_finite()).map(|b| b.rem_euclid(360.0)),
            radius: r.radius.filter(|x| x.is_finite()).unwrap_or(120.0).clamp(20.0, 400.0), stops,
        };
        let a = self.app.clone();
        heavy_ok(&self.app.heavy, move || identify::identify(&a, &q)).await
    }

    async fn r#match(&self, r: Request<pb::MatchRequest>) -> Result<Response<pb::MatchResponse>, Status> {
        let r = r.into_inner();
        let (dep, arr) = (at(r.dep)?.unix(), at_opt(r.arr)?.map(Moment::unix));
        let from = liveapi::station_of(&self.app, &r.from).ok_or_else(|| Status::invalid_argument("unknown station"))?;
        let to = r.to.as_deref().map(|t| liveapi::station_of(&self.app, t).ok_or_else(|| Status::invalid_argument("unknown station"))).transpose()?;
        let a = self.app.clone();
        heavy_ok(&self.app.due_slots, move || liveapi::match_trip(&a, &liveapi::MatchQuery { from, dep, to, arr, line: &r.line, number: &r.number })).await
    }

    async fn save_share(&self, r: Request<pb::SharedJourney>) -> Result<Response<pb::SaveShareResponse>, Status> {
        let client = shares::client(&r.metadata().clone().into_headers());
        let s = r.into_inner().try_into().map_err(Status::invalid_argument)?;
        let (id, _) = shares::keep(&self.shares, s, &client).await.map_err(|(status, msg)| status_of(status, msg))?;
        Ok(Response::new(pb::SaveShareResponse { id, app: shares::app_of(&self.shares).to_string() }))
    }

    async fn get_share(&self, r: Request<pb::GetShareRequest>) -> Result<Response<pb::SharedJourney>, Status> {
        shares::fetch(&self.shares, r.into_inner().id).await.map(|s| Response::new(s.into())).ok_or_else(|| Status::not_found("no such shared journey"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::moment::now_unix;
    use kante_core::geo::LatLon;
    use kante_core::time::{self, Date};

    fn svc_of(edit: impl FnOnce(&mut Timetable)) -> Service {
        let (today, pos) = (time::from_unix(now_unix()).0, LatLon::from_deg(46.949, 7.439));
        let mut tt = Timetable {
            start_date: today - 1, n_days: 3, service_words: 1, strings: [""].into_iter().collect(),
            stations: vec![Station { gtfs_id: "st".into(), name: "Bern".into(), pos, didok: 0, stops: vec![0], weight: 1, modes: 0 }],
            stops: vec![Stop {
                gtfs_id: "q".into(), sloid: String::new(), station: 0, pos, label: String::new(), sectors: String::new(),
                precision: Precision::Edge, compass: -1, access: QuayAccess::Unknown, modes: 0,
            }],
            stop_pattern_off: vec![0, 0].into(), ..Timetable::default()
        };
        edit(&mut tt);
        let mut app = App::bare(tt);
        for fp in [&mut app.fp_normal, &mut app.fp_step_free, &mut app.fp_few] { fp.off = vec![0; app.tt.stops.len() + 1].into(); }
        Service { app: Arc::new(app), shares: Shares::open(std::env::temp_dir().join(format!("kante-grpc-test-{}", std::process::id())), String::new()) }
    }
    fn refused_for_time<T>(r: Result<Response<T>, Status>) -> bool {
        r.err().is_some_and(|s| s.code() == tonic::Code::InvalidArgument && s.message().contains("time out of range"))
    }
    fn far_times() -> [u32; 3] { [now_unix() as u32 + 500 * 86_400, 0, u32::MAX] }
    fn place(lat: f64, lon: f64) -> Option<pb::PlaceRef> { Some(pb::PlaceRef { pos: Some(wire::ll(lat, lon)), ..Default::default() }) }
    fn plan_req(time: Option<u32>, arrive_by: bool, page: Option<String>) -> Request<pb::PlanRequest> {
        Request::new(pb::PlanRequest {
            start: Some(pb::plan_request::Start::From(place(46.949, 7.439).unwrap())), to: place(46.95, 7.44), time, arrive_by, page, ..Default::default()
        })
    }

    #[test]
    fn times_are_expected_and_aimed() {
        let quay = pb::Quay {
            id: "q".into(), noun: pb::QuayNoun::Edge as i32, pos: Some(wire::ll(46.9, 7.4)),
            precision: pb::QuayPrecision::Edge as i32, modes: vec![pb::Mode::Tram as i32], ..Default::default()
        };
        let p = wire::stop_call(3, quay, Some(1000), Some(1060), Some(120), None, None, false, false, true, Some((1, 3)));
        assert_eq!((p.arr, p.aimed_arr, p.dep, p.aimed_dep), (Some(1120), Some(1000), Some(1060), None));
        let (o, q) = (p.occupancy.unwrap(), p.quay.unwrap());
        assert_eq!((o.first(), o.second()), (pb::OccupancyLevel::Low, pb::OccupancyLevel::High));
        assert_eq!((q.pos.unwrap().lat(), q.noun(), q.modes().collect::<Vec<_>>()), (46.9, pb::QuayNoun::Edge, vec![pb::Mode::Tram]));
    }

    #[test]
    fn a_path_is_an_encoded_polyline_of_1e7_degrees() {
        assert_eq!(wire::polyline([(3_850_000, -12_020_000), (4_070_000, -12_095_000), (4_325_200, -12_645_300)]), "_p~iF~ps|U_ulLnnqC_mqNvxq`@");
        assert_eq!(wire::path(&[[7.4402065, 46.9481075], [7.4402066, 46.9481075]]), wire::polyline([(469_481_075, 74_402_065), (469_481_075, 74_402_066)]));
        let c = wire::coord([7.4402064999999995, 46.9481075]);
        assert_eq!((c.lat_e7, c.lon_e7, c.lon()), (469_481_075, 74_402_065, 7.4402065));
    }

    #[tokio::test]
    async fn departures_time_range_top_up_and_slots() {
        use pb::departures_request::At;
        let s = svc_of(|_| {});
        let dep = |at: At, time: Option<u32>, top_up: Option<u32>| Request::new(pb::DeparturesRequest { at: Some(at), time, top_up, ..Default::default() });
        assert!(s.departures(dep(At::Station("st".into()), None, None)).await.is_ok());
        assert!(s.departures(dep(At::Station("st".into()), Some(now_unix() as u32), None)).await.is_ok());
        for t in far_times() {
            assert!(refused_for_time(s.departures(dep(At::Station("st".into()), Some(t), None)).await));
            assert!(refused_for_time(s.departures(dep(At::Quay("q".into()), Some(t), None)).await));
        }
        let tops = |r: Result<Response<pb::DeparturesResponse>, Status>| r.unwrap().into_inner().top_ups;
        let t = tops(s.departures(dep(At::Station("st".into()), None, Some(6))).await);
        assert_eq!(t.iter().map(|q| (q.quay_id.as_str(), q.departures.len())).collect::<Vec<_>>(), [("q", 0)]);
        assert!(tops(s.departures(dep(At::Station("st".into()), None, None)).await).is_empty());
        assert!(tops(s.departures(dep(At::Quay("q".into()), None, Some(6))).await).is_empty());
        assert!(s.get_meta(Request::new(pb::MetaRequest {})).await.unwrap().into_inner().features.iter().any(|f| f == "departures-top-up"));

        let slots = s.app.due_slots.clone();
        let all = slots.clone().acquire_many_owned(slots.available_permits() as u32).await.unwrap();
        let dep0 = || dep(At::Station("st".into()), None, None);
        let matched = || Request::new(pb::MatchRequest { from: "st:st".into(), dep: now_unix() as u32, ..Default::default() });
        let wait = std::time::Duration::from_millis(100);
        assert!(tokio::time::timeout(wait, s.departures(dep0())).await.is_err() && tokio::time::timeout(wait, s.r#match(matched())).await.is_err());
        for at in [Some(At::Station("nope".into())), Some(At::Quay("nope".into())), None] {
            let r = tokio::time::timeout(wait, s.departures(Request::new(pb::DeparturesRequest { at, ..Default::default() }))).await.unwrap();
            assert_eq!(r.err().map(|e| e.code()), Some(tonic::Code::InvalidArgument));
        }
        let r = tokio::time::timeout(wait, s.r#match(Request::new(pb::MatchRequest { from: "nope".into(), dep: now_unix() as u32, ..Default::default() }))).await.unwrap();
        assert_eq!(r.err().map(|e| e.code()), Some(tonic::Code::InvalidArgument));
        drop(all);
        assert!(s.departures(dep0()).await.is_ok() && s.r#match(matched()).await.is_ok());
        slots.close();
        assert_eq!(s.departures(dep0()).await.err().map(|e| e.code()), Some(tonic::Code::Unavailable));
        assert_eq!(s.r#match(matched()).await.err().map(|e| e.code()), Some(tonic::Code::Unavailable));
    }

    #[tokio::test]
    async fn time_range_and_timetable_bounds_across_calls() {
        let (s, now) = (svc_of(|_| {}), now_unix() as u32);
        let bbox = Some(pb::BBox { south_west: Some(wire::ll(46.94, 7.43)), north_east: Some(wire::ll(46.95, 7.44)) });
        let trip = |t| Request::new(pb::TripRequest { id: "x".into(), date: "2026-01-01".into(), t: Some(t) });
        let vehicles = |t| Request::new(pb::VehiclesRequest { bbox, t: Some(t) });
        let due = |t| Request::new(pb::DueRequest { at: Some(pb::due_request::At::Station("st:st".into())), t: Some(t), ..Default::default() });
        let identify = |t| Request::new(pb::IdentifyRequest { pos: Some(wire::ll(46.949, 7.439)), t: Some(t), ..Default::default() });
        let matched = |dep, arr| Request::new(pb::MatchRequest { from: "st:st".into(), dep, arr, ..Default::default() });
        let walk = |t| Request::new(pb::WalkRequest { from: place(46.949, 7.439), to: place(46.95, 7.44), time: Some(t), ..Default::default() });
        for t in far_times() {
            assert!(refused_for_time(s.get_trip(trip(t)).await) && refused_for_time(s.vehicles(vehicles(t)).await));
            assert!(refused_for_time(s.due(due(t)).await) && refused_for_time(s.identify(identify(t)).await));
            assert!(refused_for_time(s.r#match(matched(t, None)).await) && refused_for_time(s.r#match(matched(now, Some(t))).await));
            assert!(refused_for_time(s.plan(plan_req(Some(t), false, None)).await) && refused_for_time(s.plan(plan_req(Some(t), true, None)).await));
            assert!(refused_for_time(s.plan(plan_req(None, false, Some(format!("l:{t}")))).await));
            assert!(refused_for_time(s.plan(plan_req(None, false, Some(format!("e:{t}")))).await));
            assert!(refused_for_time(s.plan_walk(walk(t)).await));
        }
        assert!(s.vehicles(vehicles(now)).await.is_ok() && s.due(due(now)).await.is_ok() && s.identify(identify(now)).await.is_ok());
        assert!(s.r#match(matched(now, Some(now + 3600))).await.is_ok() && !refused_for_time(s.get_trip(trip(now)).await));
        for page in [format!("l:{now}"), format!("e:{now}")] {
            assert!(!refused_for_time(s.plan(plan_req(None, false, Some(page))).await));
        }
        assert!(!refused_for_time(s.plan(plan_req(Some(now), false, None)).await) && !refused_for_time(s.plan_walk(walk(now)).await));

        let (today, at_d) = (time::from_unix(now_unix()).0, |day: Date, secs: i32| Some(time::to_unix(day, secs) as u32));
        let out = |r: Result<Response<pb::PlanResponse>, Status>| r.err().filter(|s| s.code() == tonic::Code::OutOfRange).map(|s| s.message().to_string());
        let last = time::fmt_date(today + 1);
        for arrive_by in [false, true] {
            let e = out(s.plan(plan_req(at_d(today + 3, 3600), arrive_by, None)).await).unwrap();
            assert!(e.contains(&last) && e.contains(&time::fmt_date(today + 3)));
            assert!(out(s.plan(plan_req(at_d(today - 2, 12 * 3600), arrive_by, None)).await).is_some());
            for (d, sec) in [(today + 1, 22 * 3600 + 1800), (today - 1, 3600), (today + 2, 1800)] {
                assert!(out(s.plan(plan_req(at_d(d, sec), arrive_by, None)).await).is_none());
            }
            assert!(out(s.plan(plan_req(at_d(today + 2, 12 * 3600), arrive_by, None)).await).unwrap().contains(&last));
        }
        assert!(out(s.plan(plan_req(None, false, Some(format!("l:{}", time::to_unix(today + 5, 3600))))).await).is_none());
    }

    #[tokio::test]
    async fn onboard_date_validation_and_never_rides_from_first_stop() {
        let s = svc_of(|tt| {
            tt.strings.push("t1");
            tt.trips = vec![Trip { pattern: 0, service: 0, headsign: 0, short_name: 0, gtfs_id: 1, sjyid: 0, flags: 0, headway_s: 0, pad: 0 }].into();
            tt.service_bits = vec![0b010].into();
        });
        let today = time::from_unix(now_unix()).0;
        let (day, ymd) = (time::fmt_date(today), time::fmt_date(today).replace('-', ""));
        let checked = |trip: &str, date: &str| onboard_of(&s.app, &pb::OnboardRef { trip_id: trip.into(), service_date: date.into(), next_seq: None }).map_err(|e| e.code());
        assert_eq!((checked("t1", &day).ok(), checked("t1", &ymd).ok()), (Some((0, today)), Some((0, today))));
        for (trip, d) in [("t1", time::fmt_date(today + 1)), ("t1", time::fmt_date(today - 1)), ("nope", day.clone())] {
            assert_eq!(checked(trip, &d).err(), Some(tonic::Code::NotFound));
        }
        for date in [
            "19700101".into(), "20990101".into(), "0000-01-01".into(), "99991231".into(), format!("x{ymd}"),
            format!("{ymd}0"), day.replace('-', "/"), format!("{}-{}", &ymd[..3], &ymd[3..]), ymd[..7].to_string(), String::new(),
        ] {
            assert_eq!(checked("t1", &date).err(), Some(tonic::Code::InvalidArgument), "{date}");
        }
        let plan = |trip: &str, date: &str| Request::new(pb::PlanRequest {
            start: Some(pb::plan_request::Start::Onboard(pb::OnboardRef { trip_id: trip.into(), service_date: date.into(), next_seq: Some(1) })),
            to: place(46.95, 7.44), ..Default::default()
        });
        for (trip, d, want) in [
            ("t1", "19700101".into(), tonic::Code::InvalidArgument), ("t1", format!("a{ymd}"), tonic::Code::InvalidArgument),
            ("t1", time::fmt_date(today + 1), tonic::Code::NotFound), ("nope", day, tonic::Code::NotFound),
        ] {
            assert_eq!(s.plan(plan(trip, &d)).await.err().map(|e| e.code()), Some(want));
        }

        let s2 = svc_of(|tt| {
            for (id, lat) in [("b", 46.96), ("c", 46.97)] {
                let (pos, n) = (LatLon::from_deg(lat, 7.439), tt.stops.len() as u32);
                tt.stations.push(Station { gtfs_id: id.into(), name: id.into(), pos, didok: 0, stops: vec![n], weight: 1, modes: 0 });
                tt.stops.push(Stop { gtfs_id: id.into(), station: n, pos, ..tt.stops[0].clone() });
            }
            tt.strings.push("t1");
            tt.agencies = vec![Agency { gtfs_id: "a".into(), name: "A".into() }];
            tt.lines = vec![Line { gtfs_route_id: "1".into(), name: "1".into(), category: String::new(), mode: Mode::Bus, route_type: 0, agency: 0 }];
            tt.patterns = vec![Pattern { line: 0, stops_off: 0, n_stops: 3, trips_off: 0, n_trips: 1 }];
            (tt.pattern_stops, tt.pattern_flags) = (vec![0, 1, 2].into(), vec![0; 3].into());
            tt.trips = vec![Trip { pattern: 0, service: 0, headsign: 0, short_name: 0, gtfs_id: 1, sjyid: 0, flags: 0, headway_s: 0, pad: 0 }].into();
            tt.set_times(&[600, 610, 620].iter().flat_map(|m| [m * 60, m * 60]).collect::<Vec<i32>>());
            tt.service_bits = vec![0b010].into();
            (tt.stop_pattern_off, tt.stop_patterns) = (vec![0, 1, 2, 3].into(), vec![(0, 0), (0, 1), (0, 2)]);
        });
        let at_m = Moment::try_from(time::to_unix(today, 9 * 3600)).unwrap();
        for next_seq in [Some(0), Some(1), None] {
            let req = pb::PlanRequest {
                start: Some(pb::plan_request::Start::Onboard(pb::OnboardRef { trip_id: "t1".into(), service_date: time::fmt_date(today), next_seq })),
                to: Some(pb::PlaceRef { id: Some("st:c".into()), ..Default::default() }), ..Default::default()
            };
            let r = s2.app.plan(&req, Some(at_m), None).unwrap();
            assert!(!r.journeys.is_empty());
            for j in &r.journeys {
                assert!(j.arr == wire::ts(time::to_unix(today, 620 * 60)) && j.duration_s >= 0);
                for l in &j.legs {
                    if let Some(pb::leg::Kind::Ride(r)) = &l.kind {
                        assert!(r.from.as_ref().unwrap().seq >= 1 && r.from.as_ref().unwrap().arr.is_some() && r.to.as_ref().unwrap().arr.is_some());
                    }
                }
            }
        }
    }

    #[test]
    fn every_float_a_request_can_carry_is_made_finite() {
        use prost::Message;
        use prost_types::{field_descriptor_proto::Type, DescriptorProto};
        use std::collections::HashMap;

        let options = pb::PlanOptions { walk_speed: Some(f32::INFINITY), max_walk_min: Some(f32::NAN), transfer_margin_s: Some(60), ..Default::default() };
        let pl = pb::PlaceRef { id: Some("st:1".into()), heading: Some(f32::NAN), ..Default::default() };
        let mut r = pb::PlanRequest { start: Some(pb::plan_request::Start::From(pl.clone())), to: Some(pl), options: Some(options), ..Default::default() };
        r.finite();
        let (opt, d) = (wire::options(r.options.as_ref()), wire::PlanOptions::default());
        assert_eq!((opt.walk_speed, opt.max_walk_min, opt.transfer_margin_s), (d.walk_speed, d.max_walk_min, 60));
        let from_h = match &r.start { Some(pb::plan_request::Start::From(f)) => f.heading, _ => None };
        assert_eq!((from_h, r.to.unwrap().heading), (None, None));
        let mut due = pb::DueRequest { radius: Some(f32::NEG_INFINITY), ..Default::default() };
        due.finite();
        assert_eq!(due.radius, None);

        let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../proto");
        let fds = protox::compile([root.join("kante/v1/engine.proto")], [&root]).unwrap();
        let file = fds.file.iter().find(|f| f.name() == "kante/v1/engine.proto").unwrap();
        fn index<'a>(prefix: &str, ms: &'a [DescriptorProto], out: &mut HashMap<String, &'a DescriptorProto>) {
            for m in ms {
                let name = format!("{prefix}.{}", m.name());
                index(&name, &m.nested_type, out);
                out.insert(name, m);
            }
        }
        let mut messages = HashMap::new();
        index(&format!(".{}", file.package()), &file.message_type, &mut messages);

        type Path = Vec<(u32, Type, String)>;
        fn floats(messages: &HashMap<String, &DescriptorProto>, name: &str, way: &mut Path, seen: &mut Vec<String>, out: &mut Vec<Path>) {
            seen.push(name.to_string());
            for f in &messages[name].field {
                way.push((f.number() as u32, f.r#type(), f.name().to_string()));
                match f.r#type() {
                    Type::Float | Type::Double => out.push(way.clone()),
                    Type::Message if !seen.iter().any(|s| s == f.type_name()) => floats(messages, f.type_name(), way, seen, out),
                    _ => {}
                }
                way.pop();
            }
            seen.pop();
        }
        fn varint(mut v: u64, out: &mut Vec<u8>) {
            while v >= 0x80 {
                out.push(v as u8 | 0x80);
                v >>= 7;
            }
            out.push(v as u8);
        }
        fn nan_request(path: &Path) -> (Vec<u8>, Vec<u8>) {
            let (n, ty, _) = path.last().unwrap();
            let nan = if *ty == Type::Float { f32::NAN.to_le_bytes().to_vec() } else { f64::NAN.to_le_bytes().to_vec() };
            let mut bytes = Vec::new();
            varint(u64::from(n << 3 | if *ty == Type::Float { 5 } else { 1 }), &mut bytes);
            bytes.extend(&nan);
            for (n, _, _) in path.iter().rev().skip(1) {
                let mut outer = Vec::new();
                varint(u64::from(n << 3 | 2), &mut outer);
                varint(bytes.len() as u64, &mut outer);
                outer.extend(bytes);
                bytes = outer;
            }
            (bytes, nan)
        }
        fn decoded<M: Message + Default + Finite>(bytes: &[u8]) -> Vec<u8> {
            let mut m = M::decode(bytes).unwrap();
            m.finite();
            m.encode_to_vec()
        }
        type Decode = fn(&[u8]) -> Vec<u8>;
        macro_rules! decoders { ($($t:ident),*) => { HashMap::<&str, Decode>::from([$((stringify!($t), decoded::<pb::$t> as Decode)),*]) }; }
        let by_type = decoders!(
            MetaRequest, SearchRequest, ReverseRequest, PlanRequest, WalkRequest, ReachRequest, DeparturesRequest, TripRequest,
            FormationRequest, VehiclesRequest, StreamVehiclesRequest, DueRequest, IdentifyRequest, MatchRequest, SharedJourney, GetShareRequest
        );
        let mut checked = 0;
        for method in &file.service[0].method {
            let input = method.input_type();
            let short = input.rsplit('.').next().unwrap();
            let decode = by_type.get(short).unwrap_or_else(|| panic!("{}'s request {short}: add it to this test", method.name()));
            let mut paths = Vec::new();
            floats(&messages, input, &mut Vec::new(), &mut Vec::new(), &mut paths);
            for path in paths {
                let (bytes, nan) = nan_request(&path);
                assert!(!decode(&bytes).windows(nan.len()).any(|w| w == nan), "{short}.{}", path.iter().map(|p| p.2.as_str()).collect::<Vec<_>>().join("."));
                checked += 1;
            }
        }
        assert!(checked >= 17, "only {checked} floats found in the requests");
    }

    #[tokio::test]
    async fn shared_journey_validation_and_json_grpc_dedup() {
        let now = now_unix() as u32;
        let end = |title: &str, lat_e7, lon_e7| pb::ShareEnd { title: title.into(), subtitle: None, pos: Some(pb::Coord { lat_e7, lon_e7 }), kante_id: None };
        let shared = pb::SharedJourney {
            from: Some(end("Bern, Bahnhof", 469_481_075, 74_402_065)), to: Some(end("Zürich HB", 473_780_600, 85_402_100)),
            mode: pb::TimeMode::Depart as i32, at: now + 3_600, rides: "1.TA.91-8-B-j26-1.1.H|2026-12-07|3|5".into(), description: "IC 8".into(),
            options: Some(pb::PlanOptions {
                walk_speed: Some(1.3), max_walk_min: Some(20.0), transfer_margin_s: Some(120),
                stairs: pb::Stairs::Avoid as i32, modes: vec![pb::Mode::Rail as i32], ..Default::default()
            }),
            core: None,
            via: None,
            via_stay_s: 0,
        };
        assert!(shares::Shared::try_from(shared.clone()).is_ok());
        let olten = pb::ShareEnd { title: "Olten".into(), subtitle: None, pos: Some(pb::Coord { lat_e7: 473_518_000, lon_e7: 79_078_000 }), kante_id: Some("st:8500218".into()) };
        let sent_via = pb::SharedJourney { via: Some(olten.clone()), via_stay_s: 900, ..shared.clone() };
        let kept_via = shares::Shared::try_from(sent_via.clone()).unwrap();
        assert_eq!((kept_via.via.as_ref().map(|v| v.title.as_str()), kept_via.via_stay_s), (Some("Olten"), Some(900)));
        assert_eq!(pb::SharedJourney::from(kept_via), sent_via);
        assert_eq!(shares::Shared::try_from(pb::SharedJourney { via: Some(olten.clone()), ..shared.clone() }).unwrap().via_stay_s, None);
        assert_eq!(pb::SharedJourney::from(shares::Shared::try_from(shared.clone()).unwrap()), shared);
        assert!(shares::Shared::try_from(pb::SharedJourney { via: Some(pb::ShareEnd { pos: None, ..olten }), ..shared.clone() }).is_err());
        for broken in [
            pb::SharedJourney { from: None, ..shared.clone() },
            pb::SharedJourney { to: None, ..shared.clone() },
            pb::SharedJourney { to: Some(pb::ShareEnd { pos: None, ..shared.to.clone().unwrap() }), ..shared.clone() },
        ] {
            assert!(shares::Shared::try_from(broken).is_err());
        }
        let dir = std::env::temp_dir().join(format!("kante-grpc-shares-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let store = Shares::open(dir.clone(), String::new());
        let json = serde_json::json!({
            "from": { "title": "Bern, Bahnhof", "lngLat": [7.4402064999999995, 46.9481075] },
            "to": { "title": "Zürich HB", "lngLat": [8.54021, 47.37806] },
            "mode": "dep", "at": now + 3_600, "rides": "1.TA.91-8-B-j26-1.1.H|2026-12-07|3|5", "description": "IC 8",
            "options": { "walkSpeed": 1.3, "maxWalkMin": 20, "transferMarginS": 120, "stairs": "avoid", "modes": ["rail"] }
        });
        let (a, new) = shares::keep(&store, serde_json::from_value(json).unwrap(), "a").await.unwrap();
        assert!(new);
        assert_eq!(shares::keep(&store, shared.try_into().unwrap(), "b").await.unwrap(), (a, false));
        let _ = std::fs::remove_dir_all(&dir);
    }

    fn st_ref(id: &str) -> Option<pb::PlaceRef> { Some(pb::PlaceRef { id: Some(format!("st:{id}")), ..Default::default() }) }

    fn bern_b_c_at(mins: [i32; 6]) -> Service {
        svc_of(|tt| {
            for (id, lat) in [("b", 46.96), ("c", 47.06)] {
                let (pos, n) = (LatLon::from_deg(lat, 7.439), tt.stops.len() as u32);
                tt.stations.push(Station { gtfs_id: id.into(), name: id.into(), pos, didok: 0, stops: vec![n], weight: 1, modes: 0 });
                tt.stops.push(Stop { gtfs_id: id.into(), station: n, pos, ..tt.stops[0].clone() });
            }
            for s in ["t1", "t2"] { tt.strings.push(s); }
            tt.agencies = vec![Agency { gtfs_id: "a".into(), name: "A".into() }];
            tt.lines = vec![Line { gtfs_route_id: "1".into(), name: "1".into(), category: String::new(), mode: Mode::Bus, route_type: 0, agency: 0 }];
            tt.patterns = vec![Pattern { line: 0, stops_off: 0, n_stops: 3, trips_off: 0, n_trips: 2 }];
            (tt.pattern_stops, tt.pattern_flags) = (vec![0, 1, 2].into(), vec![0; 3].into());
            let trip = |gtfs_id| Trip { pattern: 0, service: 0, headsign: 0, short_name: 0, gtfs_id, sjyid: 0, flags: 0, headway_s: 0, pad: 0 };
            tt.trips = vec![trip(1), trip(2)].into();
            tt.set_times(&mins.iter().flat_map(|m| [m * 60, m * 60]).collect::<Vec<i32>>());
            tt.service_bits = vec![0b010, 0b010].into();
            (tt.stop_pattern_off, tt.stop_patterns) = (vec![0, 1, 2, 3].into(), vec![(0, 0), (0, 1), (0, 2)]);
        })
    }

    fn bern_b_c_then(times: [i32; 4], days: [u64; 2], edit: impl FnOnce(&mut Timetable)) -> Service {
        svc_of(|tt| {
            tt.n_days = 7;
            for (id, lat) in [("b", 47.06), ("c", 47.18)] {
                let (pos, n) = (LatLon::from_deg(lat, 7.439), tt.stops.len() as u32);
                tt.stations.push(Station { gtfs_id: id.into(), name: id.into(), pos, didok: 0, stops: vec![n], weight: 1, modes: 0 });
                tt.stops.push(Stop { gtfs_id: id.into(), station: n, pos, ..tt.stops[0].clone() });
            }
            for s in ["t1", "t2"] { tt.strings.push(s); }
            tt.agencies = vec![Agency { gtfs_id: "a".into(), name: "A".into() }];
            tt.lines = vec![Line { gtfs_route_id: "1".into(), name: "1".into(), category: String::new(), mode: Mode::Bus, route_type: 0, agency: 0 }];
            tt.patterns = vec![Pattern { line: 0, stops_off: 0, n_stops: 2, trips_off: 0, n_trips: 1 }, Pattern { line: 0, stops_off: 2, n_stops: 2, trips_off: 1, n_trips: 1 }];
            (tt.pattern_stops, tt.pattern_flags) = (vec![0, 1, 1, 2].into(), vec![0; 4].into());
            let trip = |pattern, service, gtfs_id| Trip { pattern, service, headsign: 0, short_name: 0, gtfs_id, sjyid: 0, flags: 0, headway_s: 0, pad: 0 };
            tt.trips = vec![trip(0, 0, 1), trip(1, 1, 2)].into();
            tt.set_times(&times.iter().flat_map(|m| [m * 60, m * 60]).collect::<Vec<i32>>());
            tt.service_bits = days.to_vec().into();
            (tt.stop_pattern_off, tt.stop_patterns) = (vec![0, 1, 3, 4].into(), vec![(0, 0), (0, 1), (1, 0), (1, 1)]);
            edit(tt);
        })
    }

    fn through_b(when: i64, stays: &[u32]) -> pb::PlanRequest {
        let via = stays.iter().map(|&stay_s| pb::Via { place: st_ref("b"), stay_s, ..Default::default() }).collect();
        pb::PlanRequest { start: Some(pb::plan_request::Start::From(st_ref("st").unwrap())), to: st_ref("c"), via, time: Some(when as u32), ..Default::default() }
    }

    async fn dep_arr(s: &Service, req: pb::PlanRequest) -> Vec<(i64, i64)> {
        s.plan(Request::new(req)).await.unwrap().into_inner().journeys.iter().map(|j| (i64::from(j.dep), i64::from(j.arr))).collect()
    }

    #[tokio::test]
    async fn via_validation_places_and_slacks() {
        let s = svc_of(|_| {});
        let feats = s.get_meta(Request::new(pb::MetaRequest {})).await.unwrap().into_inner().features;
        assert!(feats.iter().any(|f| f == "via") && feats.iter().any(|f| f == "via_place"));
        let via = |station: &str, stay_s: u32| pb::Via { station: station.into(), stay_s, place: None };
        let plan = |to: Option<pb::PlaceRef>, via: Vec<pb::Via>| Request::new(pb::PlanRequest {
            start: Some(pb::plan_request::Start::From(place(46.949, 7.439).unwrap())), to, via, ..Default::default()
        });
        let code = |r: Result<Response<pb::PlanResponse>, Status>| r.err().map(|e| e.code());
        let to_st = st_ref("st");
        for (to, v) in [
            (place(46.95, 7.44), vec![via("st:st", 0); 4]),
            (place(46.95, 7.44), vec![via("st:st", 12 * 3600 + 1)]),
            (place(46.95, 7.44), vec![via("st:st", 6 * 3600), via("st:st", 6 * 3600 + 1)]),
            (place(46.95, 7.44), vec![via("8507000", 0)]),
            (place(46.95, 7.44), vec![via("st:nope", 0)]),
            (to_st.clone(), vec![via("st:st", 0)]),
        ] {
            let e = s.plan(plan(to, v.clone())).await.err();
            assert!(e.is_some_and(|e| e.code() == tonic::Code::InvalidArgument && e.message().contains("station")), "{v:?}");
        }
        assert_eq!(code(s.plan(plan(place(46.95, 7.44), vec![via("st:st", 4 * 3600); 3])).await), None);
        let at_p = |p: Option<pb::PlaceRef>, station: &str| pb::Via { station: station.into(), stay_s: 600, place: p };
        assert_eq!(code(s.plan(plan(place(46.95, 7.44), vec![at_p(place(46.96, 7.45), ""), at_p(to_st, "8507000")])).await), None);
        for v in [at_p(place(46.95002, 7.44002), "st:st"), at_p(Some(pb::PlaceRef::default()), "st:st"), at_p(place(0.0, 0.0), "")] {
            assert_eq!(code(s.plan(plan(place(46.95, 7.44), vec![v.clone()])).await), Some(tonic::Code::InvalidArgument), "{v:?}");
        }

        // Walks to/from a place via, tight change after stay, station-after-place slack, and far destination via place.
        let (s, today) = (bern_b_c_at([600, 610, 620, 630, 640, 650]), time::from_unix(now_unix()).0);
        let req_v = |via: pb::Via| Request::new(pb::PlanRequest {
            start: Some(pb::plan_request::Start::From(st_ref("st").unwrap())), to: st_ref("c"),
            time: Some(time::to_unix(today, 9 * 3600 + 50 * 60) as u32), via: vec![via], ..Default::default()
        });
        let walk_names = |r: &pb::PlanResponse| -> Vec<(i32, String, String)> {
            r.journeys[0].legs.iter().filter_map(|l| match &l.kind {
                Some(pb::leg::Kind::Walk(w)) => Some((w.kind, w.from.as_ref().unwrap().name.clone(), w.to.as_ref().unwrap().name.clone())),
                _ => None,
            }).collect()
        };
        let r = s.plan(req_v(pb::Via { place: st_ref("b"), ..Default::default() })).await.unwrap().into_inner();
        assert_eq!((r.journeys[0].arr, walk_names(&r)), (time::to_unix(today, 620 * 60) as u32, vec![]));
        let hut = pb::Via { place: Some(pb::PlaceRef { pos: Some(wire::ll(46.96, 7.4394)), name: Some("Hut".into()), ..Default::default() }), ..Default::default() };
        let r = s.plan(req_v(hut)).await.unwrap().into_inner();
        assert_eq!((r.journeys[0].arr, walk_names(&r)), (
            time::to_unix(today, 650 * 60) as u32,
            vec![(pb::WalkKind::ToVia as i32, "b".into(), "Hut".into()), (pb::WalkKind::FromVia as i32, "Hut".into(), "b".into())],
        ));

        let r = s.plan(Request::new(pb::PlanRequest {
            start: Some(pb::plan_request::Start::From(st_ref("st").unwrap())), to: st_ref("c"),
            time: Some(time::to_unix(today, 9 * 3600 + 50 * 60) as u32),
            via: vec![pb::Via { place: st_ref("b"), stay_s: 29 * 60, ..Default::default() }],
            options: Some(pb::PlanOptions { transfer_margin_s: Some(0), ..Default::default() }), ..Default::default()
        })).await.unwrap().into_inner();
        assert_eq!(r.journeys[0].arr, time::to_unix(today, 650 * 60) as u32);
        assert!(r.journeys[0].alerts.iter().any(|a| a.kind == pb::AlertKind::TightChange as i32));

        let hut2 = pb::Via { place: Some(pb::PlaceRef { pos: Some(wire::ll(46.957, 7.439)), name: Some("Hut".into()), ..Default::default() }), stay_s: 120, ..Default::default() };
        let r = s.plan(Request::new(pb::PlanRequest {
            start: Some(pb::plan_request::Start::From(place(46.955, 7.439).unwrap())), to: st_ref("c"),
            time: Some(time::to_unix(today, 9 * 3600) as u32),
            via: vec![hut2, pb::Via { place: st_ref("b"), stay_s: 300, ..Default::default() }, pb::Via { place: st_ref("b"), stay_s: 60, ..Default::default() }],
            ..Default::default()
        })).await.unwrap().into_inner();
        let j = &r.journeys[0];
        let ride_dep = j.legs.iter().find_map(|l| match &l.kind { Some(pb::leg::Kind::Ride(r)) => r.from.as_ref()?.dep, _ => None }).unwrap();
        let from_hut = j.legs.iter().find_map(|l| match &l.kind { Some(pb::leg::Kind::Walk(w)) if w.kind() == pb::WalkKind::FromVia => Some(w.clone()), _ => None }).unwrap();
        assert_eq!(from_hut.slack_s, Some((ride_dep - from_hut.dep) as i32 - from_hut.duration_s - 360));
        assert!(from_hut.arr + 360 <= ride_dep);

        let far_hut = pb::Via {
            place: Some(pb::PlaceRef { pos: Some(wire::ll(47.06, 7.4654)), name: Some("Hut".into()), ..Default::default() }),
            stay_s: 600, ..Default::default()
        };
        let r = s.plan(Request::new(pb::PlanRequest {
            start: Some(pb::plan_request::Start::From(st_ref("st").unwrap())), to: place(47.06, 7.4917),
            time: Some(time::to_unix(today, 12 * 3600 + 30 * 60) as u32), arrive_by: true, via: vec![far_hut],
            options: Some(pb::PlanOptions { max_walk_min: Some(40.0), ..Default::default() }), ..Default::default()
        })).await.unwrap().into_inner();
        let kinds: Vec<i32> = r.journeys.last().unwrap().legs.iter().filter_map(|l| match &l.kind { Some(pb::leg::Kind::Walk(w)) => Some(w.kind), _ => None }).collect();
        assert_eq!(kinds, [pb::WalkKind::ToVia as i32, pb::WalkKind::FromVia as i32]);

        // Straight from start & to station via without own-stop walk; stays are not slack.
        let s_x = svc_of(|tt| {
            for (id, lat) in [("b", 46.96), ("c", 47.06), ("x", 46.961)] {
                let (pos, n) = (LatLon::from_deg(lat, 7.439), tt.stops.len() as u32);
                tt.stations.push(Station { gtfs_id: id.into(), name: id.into(), pos, didok: 0, stops: vec![n], weight: 1, modes: 0 });
                tt.stops.push(Stop { gtfs_id: id.into(), station: n, pos, ..tt.stops[0].clone() });
            }
            for t in ["t1", "t2", "t3"] { tt.strings.push(t); }
            tt.agencies = vec![Agency { gtfs_id: "a".into(), name: "A".into() }];
            tt.lines = vec![Line { gtfs_route_id: "1".into(), name: "1".into(), category: String::new(), mode: Mode::Bus, route_type: 0, agency: 0 }];
            tt.patterns = vec![Pattern { line: 0, stops_off: 0, n_stops: 3, trips_off: 0, n_trips: 2 }, Pattern { line: 0, stops_off: 3, n_stops: 2, trips_off: 2, n_trips: 1 }];
            (tt.pattern_stops, tt.pattern_flags) = (vec![0, 1, 2, 0, 3].into(), vec![0; 5].into());
            let trip = |pattern, gtfs_id| Trip { pattern, service: 0, headsign: 0, short_name: 0, gtfs_id, sjyid: 0, flags: 0, headway_s: 0, pad: 0 };
            tt.trips = vec![trip(0, 1), trip(0, 2), trip(1, 3)].into();
            tt.set_times(&[600, 610, 620, 630, 640, 650, 590, 600].iter().flat_map(|m| [m * 60, m * 60]).collect::<Vec<i32>>());
            tt.service_bits = vec![0b010; 3].into();
            (tt.stop_pattern_off, tt.stop_patterns) = (vec![0, 2, 3, 4, 5].into(), vec![(0, 0), (1, 0), (0, 1), (0, 2), (1, 1)]);
        });
        let at_m = |m: i32| time::to_unix(today, m * 60) as u32;
        let walks_to = |r: &pb::PlanResponse| -> Vec<(i32, String)> {
            r.journeys[0].legs.iter().filter_map(|l| match &l.kind { Some(pb::leg::Kind::Walk(w)) => Some((w.kind, w.to.as_ref().unwrap().name.clone())), _ => None }).collect()
        };
        let hut3 = pb::Via { place: Some(pb::PlaceRef { pos: Some(wire::ll(46.957, 7.439)), name: Some("Hut".into()), ..Default::default() }), ..Default::default() };
        for (arrive_by, t) in [(false, at_m(9 * 60 + 55)), (true, at_m(620))] {
            let req = pb::PlanRequest {
                start: Some(pb::plan_request::Start::From(place(46.955, 7.439).unwrap())), to: st_ref("c"),
                time: Some(t), arrive_by, via: vec![hut3.clone()], ..Default::default()
            };
            let r = s_x.plan(Request::new(req)).await.unwrap().into_inner();
            assert_eq!((r.journeys[0].arr, walks_to(&r)), (at_m(620), vec![(pb::WalkKind::ToVia as i32, "Hut".into()), (pb::WalkKind::FromVia as i32, "b".into())]));
        }
        for (stays, want_extra) in [(&[300u32][..], 300), (&[300, 60][..], 360)] {
            let via: Vec<_> = stays.iter().map(|&stay_s| pb::Via { place: st_ref("b"), stay_s, ..Default::default() }).collect();
            let req = pb::PlanRequest {
                start: Some(pb::plan_request::Start::From(st_ref("st").unwrap())), to: st_ref("c"), time: Some(at_m(9 * 60 + 45)),
                via, options: Some(pb::PlanOptions { transfer_margin_s: Some(60), ..Default::default() }), ..Default::default()
            };
            let r = s_x.plan(Request::new(req)).await.unwrap().into_inner();
            assert_eq!((r.journeys[0].arr, walks_to(&r)), (at_m(620), vec![(pb::WalkKind::ToVia as i32, "b".into())]));
            let w = r.journeys[0].legs.iter().find_map(|l| match &l.kind { Some(pb::leg::Kind::Walk(w)) => Some(w), _ => None }).unwrap();
            assert_eq!(w.slack_s, Some(600 - w.duration_s - want_extra - 60));
        }

        // Stay at first walked-to via station is not walk slack; consecutive near via places refused.
        let s_sl = bern_b_c_then([450, 480, 600, 620], [2, 2], |tt| tt.stops[1].pos = LatLon::from_deg(47.059, 7.439));
        let mut slacks = Vec::new();
        for stay in [0, 600] {
            let mut r = through_b(time::to_unix(today, 9 * 3600), &[stay]);
            r.start = Some(pb::plan_request::Start::From(place(47.058, 7.439).unwrap()));
            let j = s_sl.plan(Request::new(r)).await.unwrap().into_inner().journeys.remove(0);
            let Some(pb::leg::Kind::Walk(w)) = &j.legs[0].kind else { panic!("expected walk") };
            slacks.push(w.slack_s);
        }
        assert!(slacks[0].is_some() && slacks[0] == slacks[1]);

        let s_near = bern_b_c_then([540, 555, 615, 630], [2, 2], |_| {});
        let (one, two) = (pb::Via { place: place(47.0605, 7.439), stay_s: 300, ..Default::default() }, pb::Via { place: place(47.061, 7.439), stay_s: 300, ..Default::default() });
        let req_n = |via: Vec<pb::Via>| pb::PlanRequest { via, ..through_b(time::to_unix(today, 8 * 3600), &[]) };
        for v in [vec![one.clone()], vec![two.clone()]] { assert_eq!(dep_arr(&s_near, req_n(v)).await.len(), 1); }
        for v in [vec![one.clone(), one.clone()], vec![one, two]] {
            let e = s_near.plan(Request::new(req_n(v))).await.unwrap_err();
            assert!(e.code() == tonic::Code::InvalidArgument && e.message().contains("walking distance"));
        }
    }

    #[tokio::test]
    async fn onboard_comparison_uses_now_and_the_same_live_snapshot() {
        struct Live(Date, [kante_core::TripLive; 2]);
        impl kante_core::LiveView for Live {
            fn trip(&self, date: Date, trip: kante_core::TripIdx) -> Option<&kante_core::TripLive> {
                (date == self.0).then(|| self.1.get(trip as usize)).flatten()
            }
            fn max_delay(&self) -> i32 { 60 }
        }
        let day = time::from_unix(now_unix()).0;
        let date = time::fmt_date(day);
        let s = bern_b_c_then([600, 610, 614, 630], [2, 2], |_| {});
        let mut tram = kante_core::TripLive::uniform(2, 60);
        tram.first_live = 0;
        let mut train = kante_core::TripLive::with_stops(2);
        train.first_live = 0;
        s.app.live.write().view = Some(Arc::new(Live(day, [train.clone(), tram.clone()])));
        let at = |minute| time::to_unix(day, minute * 60) as u32;
        let onboard = pb::OnboardRef { trip_id: "t1".into(), service_date: date.clone(), next_seq: Some(1) };
        let leg = |id: &str, from: &str, to: &str, after_s| pb::ContinuationRide {
            trip_id: id.into(), service_date: date.clone(), from_seq: 0, to_seq: 1,
            from_quay: from.into(), to_quay: to.into(), after_s, stay_on_board: false,
        };
        let mut req = pb::PlanRequest {
            start: Some(pb::plan_request::Start::Onboard(onboard)),
            continuation: vec![leg("t1", "q", "b", 244), leg("t2", "b", "c", 41)],
            ..through_b(i64::from(at(610) + 56), &[])
        };
        let plan = |r| s.plan(Request::new(r));
        let answer = plan(req.clone()).await.unwrap().into_inner();
        assert_eq!(answer.current_arr, Some(at(631) + 41));
        assert_eq!(answer.journeys[0].dep, at(610) + 56);
        req.time = Some(at(610) + 57);
        assert_eq!(plan(req.clone()).await.unwrap().into_inner().current_arr, None);
        req.time = Some(at(609));
        req.continuation[1].from_quay = "different".into();
        assert_eq!(plan(req.clone()).await.unwrap().into_inner().current_arr, None);
        req.continuation[1].from_quay = "b".into();
        train.observed_pos = 1;
        train.observed_kind = kante_core::OBSERVED_DEP;
        s.app.live.write().view = Some(Arc::new(Live(day, [train, tram])));
        assert_eq!(plan(req).await.unwrap().into_inner().current_arr, None);
    }

    #[tokio::test]
    async fn via_multi_day_stays_onboard_and_late_trips() {
        let today = time::from_unix(now_unix()).0;

        // Arrive-by two days on through 12h stay takes tonight's last bus.
        let s = bern_b_c_at([1410, 1420, 1430, 1425, 1435, 1445]);
        let hut = pb::Via {
            place: Some(pb::PlaceRef { pos: Some(wire::ll(47.06, 7.443)), name: Some("Hut".into()), ..Default::default() }),
            stay_s: 12 * 3600, ..Default::default()
        };
        let by = time::to_unix(today + 2, 30 * 60) as u32;
        let r = s.plan(Request::new(pb::PlanRequest {
            start: Some(pb::plan_request::Start::From(st_ref("st").unwrap())), to: place(47.06, 7.447),
            time: Some(by), arrive_by: true, via: vec![hut], ..Default::default()
        })).await.unwrap().into_inner();
        let j = r.journeys.last().expect("a journey");
        let rdep = j.legs.iter().find_map(|l| match &l.kind { Some(pb::leg::Kind::Ride(r)) => Some(r.from.as_ref()?.dep), _ => None });
        assert!(rdep == Some(Some(time::to_unix(today, 1425 * 60) as u32)) && j.arr <= by);

        // Last look-ahead sees days of its last second; trip past 48:00 found after 2nd midnight; first ride two days on.
        let s = bern_b_c_then([0, 10, 20, 40], [0b1000, 0b10_0000], |_| {});
        assert_eq!(dep_arr(&s, through_b(time::to_unix(today, 0) - 1, &[12 * 3600])).await, [(time::to_unix(today + 2, 0), time::to_unix(today + 4, 40 * 60))]);

        let s = bern_b_c_then([2890, 2900, 120, 140], [0b10, 0b1000], |_| {});
        let want = vec![(time::to_unix(today, 2890 * 60), time::to_unix(today + 2, 140 * 60))];
        for stay in [600, 0] {
            for at in [time::to_unix(today + 2, 0) - 301, time::to_unix(today + 2, 9 * 60), time::to_unix(today + 2, 10 * 60 - 1)] {
                assert_eq!(dep_arr(&s, through_b(at, &[stay])).await, want);
            }
            assert_eq!(dep_arr(&s, pb::PlanRequest { arrive_by: true, ..through_b(want[0].1, &[stay]) }).await, want);
        }

        let s = bern_b_c_then([690, 730, 20, 40], [0b1000, 0b10000], |_| {});
        let want = vec![(time::to_unix(today + 2, 690 * 60), time::to_unix(today + 3, 40 * 60))];
        for stays in [vec![12 * 3600], vec![4 * 3600; 3]] {
            for minutes in [720, 705] { assert_eq!(dep_arr(&s, through_b(time::to_unix(today, minutes * 60), &stays)).await, want); }
        }

        // Onboard before midnight finds ride after long stay two nights on.
        let s = bern_b_c_then([1425, 1950, 10, 20], [0b10, 0b1000], |_| {});
        for arrive_by in [false, true] {
            for minutes in [1441, 1435] {
                let ob = pb::OnboardRef { trip_id: "t1".into(), service_date: time::fmt_date(today), next_seq: Some(1) };
                let req = pb::PlanRequest { start: Some(pb::plan_request::Start::Onboard(ob)), arrive_by, ..through_b(time::to_unix(today, minutes * 60), &[12 * 3600]) };
                assert_eq!(dep_arr(&s, req).await.iter().map(|j| j.1).collect::<Vec<_>>(), [time::to_unix(today + 2, 20 * 60)]);
            }
        }

        // Yesterday's service past midnight; plain arrive-by / earlier-page day bounds; ride to long stay; earlier page with stay.
        let s = bern_b_c_then([2045, 2055, 1350, 1360], [0b1, 0b10], |_| {});
        let want = vec![(time::to_unix(today, 605 * 60), time::to_unix(today, 1360 * 60))];
        for (minutes, earlier, arrive_by) in [(599, false, false), (600, false, false), (1441, true, false), (1360, false, true)] {
            let at = time::to_unix(today, minutes * 60);
            assert_eq!(dep_arr(&s, pb::PlanRequest { arrive_by, page: earlier.then(|| format!("e:{at}")), ..through_b(at, &[12 * 3600]) }).await, want);
        }
        let s = bern_b_c_then([2520, 2535, 390, 410], [0b101, 0b100], |_| {});
        let req = pb::PlanRequest { arrive_by: true, ..through_b(time::to_unix(today + 1, 450 * 60), &[]) };
        assert_eq!(dep_arr(&s, req).await, [(time::to_unix(today, 18 * 3600), time::to_unix(today + 1, 410 * 60))]);
        let s = bern_b_c_then([435, 450, 20, 40], [0b10, 0b100], |_| {});
        let at = time::to_unix(today, 8 * 3600);
        assert_eq!(dep_arr(&s, pb::PlanRequest { page: Some(format!("e:{at}")), ..through_b(at, &[]) }).await, []);
        for (times, asked) in [([1315, 1800, 20, 40], [354, 355, 360, 361]), ([1540, 2170, 20, 40], [579, 580, 730, 731])] {
            let s = bern_b_c_then(times, [0b10, 0b1000], |_| {});
            let want = vec![(time::to_unix(today, times[0] * 60), time::to_unix(today + 2, 40 * 60))];
            for minutes in asked { assert_eq!(dep_arr(&s, through_b(time::to_unix(today, minutes * 60), &[12 * 3600])).await, want); }
        }
        let s = bern_b_c_then([240, 250, 360, 370], [0b010, 0b100], |_| {});
        let req = pb::PlanRequest { time: None, page: Some(format!("e:{}", time::to_unix(today, 5 * 3600 + 50 * 60))), ..through_b(0, &[12 * 3600]) };
        assert_eq!(dep_arr(&s, req).await.last(), Some(&(time::to_unix(today, 240 * 60), time::to_unix(today + 1, 370 * 60))));

        // Late trip of the night before ridden to a stay.
        struct Late(Date, TripLive);
        impl LiveView for Late {
            fn trip(&self, d: Date, t: TripIdx) -> Option<&TripLive> { (d == self.0 && t == 0).then_some(&self.1) }
            fn max_delay(&self) -> i32 { 20 * 60 }
        }
        let s = bern_b_c_then([1500, 1510, 120, 140], [0b1, 0b10], |_| {});
        let mut late = TripLive::from_delays(&[1200; 2], &[1200; 2]);
        (late.observed_pos, late.first_live) = (0, 0);
        s.app.live.write().view = Some(Arc::new(Late(today - 1, late)));
        let want = vec![(time::to_unix(today, 80 * 60), time::to_unix(today, 140 * 60))];
        for (minutes, stay) in [(70, 600), (71, 600), (80, 600), (71, 0)] {
            assert_eq!(dep_arr(&s, through_b(time::to_unix(today, minutes * 60), &[stay])).await, want);
        }
        assert_eq!(dep_arr(&s, through_b(time::to_unix(today, 81 * 60), &[600])).await, []);
    }

    #[tokio::test]
    async fn the_best_way_through_a_stay_is_found_at_every_hour() {
        let (today, h, days) = (time::from_unix(now_unix()).0, 3600, [0b0111_1111, 0b0101_0101]);
        for [dep, arr] in [[60, 90], [700, 760], [1315, 1800], [1540, 2170], [2045, 2055], [2600, 2700]] {
            for on in [20, 720, 1430, 1700, 2500] {
                for days in [[days[0], days[1]], [days[1], days[0]], [days[1], days[1]]] {
                    let s = bern_b_c_then([dep, arr, on, on + 20], days, |_| {});
                    for stay in [600, 5 * h, 12 * h] {
                        let runs = |t: usize, at: i32| (0..7).filter(move |d| days[t] >> d & 1 == 1).map(move |d| (d, time::to_unix(today - 1 + d, at * 60)));
                        let all: Vec<(i64, i64)> = runs(0, dep)
                            .flat_map(|(a, t1)| {
                                runs(1, on)
                                    .filter(move |&(b, t2)| b.abs_diff(a) <= 2 && t2 >= t1 + (arr - dep) as i64 * 60 + stay as i64)
                                    .map(move |(_, t2)| (t1, t2 + 20 * 60))
                            })
                            .collect();
                        for t in (24..72).step_by(3).map(|k| time::to_unix(today - 1, k * h)) {
                            let first = [0, 16, 32].into_iter().find_map(|k| all.iter().filter(|j| (t + k * h as i64..=t + (k + 16) * h as i64).contains(&j.0)).map(|j| j.1).min());
                            assert_eq!(dep_arr(&s, through_b(t, &[stay as u32])).await.iter().map(|j| j.1).min(), first);
                            let last = all.iter().filter(|j| j.1 <= t && j.0 >= t - (14 * h + stay) as i64).map(|j| j.0).max();
                            assert_eq!(dep_arr(&s, pb::PlanRequest { arrive_by: true, ..through_b(t, &[stay as u32]) }).await.iter().map(|j| j.0).max(), last);
                        }
                    }
                }
            }
        }
    }
}
