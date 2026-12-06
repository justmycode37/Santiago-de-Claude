//! HTTP handlers. Thin: parse, call into `App`, serialise.

use crate::json;
use crate::liveapi;
use crate::moment::Moment;
use crate::state::App;
use axum::extract::{Query as Q, State};
use axum::http::{header, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Json, Router};
use kante_core::geo::{BBox, LatLon};
use kante_core::time;
use kante_core::*;
use serde::Deserialize;
use std::sync::Arc;

type S = State<Arc<App>>;

pub struct ApiError(pub StatusCode, pub String);

impl IntoResponse for ApiError {
    fn into_response(self) -> Response {
        (self.0, Json(serde_json::json!({ "error": self.1 }))).into_response()
    }
}

fn bad(msg: impl Into<String>) -> ApiError {
    ApiError(StatusCode::BAD_REQUEST, msg.into())
}

/// A latitude the grid and the metric approximations can work with.
fn valid_lat(lat: f64) -> bool {
    lat.is_finite() && (-85.0..=85.0).contains(&lat)
}

pub fn routes(app: Arc<App>) -> Router {
    Router::new()
        .route("/api/meta", get(meta))
        .route("/api/search", get(search))
        .route("/api/reverse", get(reverse))
        .route("/api/departures", get(departures))
        .route("/api/trip", get(trip))
        .route("/api/vehicles", get(vehicles))
        .route("/api/due", get(due))
        .route("/api/identify", get(identify))
        .route("/api/match", get(match_trip))
        .route("/api/stream", get(stream))
        .route("/api/plan", post(plan))
        .route("/api/walk", post(walk))
        .route("/api/reach", post(reach))
        .route("/api/formation", get(crate::formation::formation))
        .with_state(app)
}

// ------------------------------------------------------------------ meta

/// The commit the engine was built from, if the build was told (`KANTE_COMMIT=<sha> cargo build`; cargo builds again
/// when it changes); None for a build without it.
const BUILD_COMMIT: Option<&str> = option_env!("KANTE_COMMIT");

/// The folder the running executable is in: the release, for an engine `deploy/` built.
fn release() -> Option<String> {
    static RELEASE: std::sync::OnceLock<Option<String>> = std::sync::OnceLock::new();
    RELEASE
        .get_or_init(|| std::env::current_exe().ok()?.parent()?.file_name()?.to_str().map(str::to_string))
        .clone()
}

async fn meta(State(app): S) -> Json<json::MetaResponse> {
    Json(meta_of(&app))
}

pub fn meta_of(app: &App) -> json::MetaResponse {
    let tt = &app.tt;
    let b = &app.walk_bbox;
    json::MetaResponse {
        feed_version: tt.feed_version.clone(),
        valid_from: time::fmt_date(tt.start_date),
        valid_to: time::fmt_date(tt.end_date()),
        walk_bbox: [b.min.lon_deg(), b.min.lat_deg(), b.max.lon_deg(), b.max.lat_deg()],
        realtime: app.live.read().meta.clone(),
        features: vec!["match", "due", "stream", "extras", "gtfs-rt", "identify", "quay-sloid", "hills", "formation"],
        counts: json::Counts {
            stations: tt.stations.len(),
            quays: tt.stops.len(),
            trips: tt.trips.len(),
            walk_edges: app.walk.as_ref().map(|w| w.graph().edges.len()).unwrap_or(0),
            doors: app.doors.as_ref().map(|d| d.doors.doors.len()).unwrap_or(0),
            register_doors: app.doors.as_ref().map(|d| d.register_doors).unwrap_or(0),
            sloped_edges: app.walk.as_ref().map(|w| w.graph().slopes.iter().filter(|s| s.up_dm > 0 || s.down_dm > 0).count()).unwrap_or(0),
        },
        attribution: vec!["Timetable and real-time data: opentransportdata.swiss", "Walking network: © OpenStreetMap contributors (ODbL)", "Base map and heights: © swisstopo"],
        commit: BUILD_COMMIT,
        release: release(),
    }
}

// ------------------------------------------------------------------ search

#[derive(Deserialize)]
pub struct SearchParams {
    #[serde(default)]
    pub q: String,
    pub lat: Option<f64>,
    pub lon: Option<f64>,
    pub limit: Option<usize>,
}

async fn search(State(app): S, Q(p): Q<SearchParams>) -> Json<json::SearchResponse> {
    Json(search_of(&app, p))
}

pub fn search_of(app: &App, p: SearchParams) -> json::SearchResponse {
    let near = match (p.lat, p.lon) {
        (Some(a), Some(b)) => Some(LatLon::from_deg(a, b)),
        _ => None,
    };
    let limit = p.limit.unwrap_or(10).clamp(1, 30);
    let results = match &app.search {
        Some(idx) => idx.search(&p.q, near, limit).iter().map(|h| app.hit_place(h, near)).collect(),
        None => fallback_station_search(app, &p.q, near, limit),
    };
    json::SearchResponse { results }
}

/// Station-only search used until the full index has been built.
fn fallback_station_search(app: &App, q: &str, near: Option<LatLon>, limit: usize) -> Vec<json::Place> {
    let q = text::normalize(q);
    if q.is_empty() {
        return vec![];
    }
    let tokens: Vec<&str> = q.split(' ').collect();
    let mut hits: Vec<(f32, u32)> = Vec::new();
    for (i, name) in app.station_norm.iter().enumerate() {
        let all = tokens.iter().all(|t| name.split(' ').any(|w| w.starts_with(t)));
        if !all {
            continue;
        }
        let st = &app.tt.stations[i];
        let mut score = (st.weight as f32 + 1.0).ln();
        if name == &q {
            score += 6.0;
        } else if name.starts_with(&q) {
            score += 3.0;
        }
        if let Some(n) = near {
            score += 3.0 / (1.0 + st.pos.dist_m(&n) / 3000.0);
        }
        hits.push((score, i as u32));
    }
    hits.sort_by(|a, b| b.0.total_cmp(&a.0));
    hits.truncate(limit);
    hits.into_iter()
        .map(|(_, i)| {
            let mut p = app.station_place(i);
            p.dist_m = near.map(|n| n.dist_m(&app.tt.stations[i as usize].pos) as u32);
            p
        })
        .collect()
}

/// GET /api/reverse?lat=&lon= → the place a dropped pin should be called.
async fn reverse(State(app): S, Q(p): Q<LatLonParams>) -> Result<Json<json::Place>, ApiError> {
    reverse_of(&app, p.lat, p.lon).map(Json)
}

pub fn reverse_of(app: &App, lat: f64, lon: f64) -> Result<json::Place, ApiError> {
    let r = json::PlaceRef { id: None, lat: Some(lat), lon: Some(lon), name: None, quay: None, exact: false, heading: None };
    app.resolve(&r).map(|e| e.place).map_err(bad)
}

#[derive(Deserialize)]
struct LatLonParams {
    lat: f64,
    lon: f64,
}

// ------------------------------------------------------------------ bounding boxes

fn parse_bbox(s: &str) -> Result<BBox, ApiError> {
    let v: Vec<f64> = s.split(',').filter_map(|x| x.trim().parse().ok()).collect();
    bbox_of(&v)
}

/// A box from [west, south, east, north].
pub fn bbox_of(v: &[f64]) -> Result<BBox, ApiError> {
    if v.len() != 4 || v[0] > v[2] || v[1] > v[3] || !v.iter().all(|x| x.is_finite()) || !valid_lat(v[1]) || !valid_lat(v[3]) || v[0] < -180.0 || v[2] > 180.0 {
        return Err(bad("bbox must be west,south,east,north"));
    }
    Ok(BBox::from_deg(v[1], v[0], v[3], v[2]))
}

#[derive(Deserialize)]
struct BboxParams {
    bbox: String,
    t: Option<Moment>,
}

// ------------------------------------------------------------------ departures / trip

#[derive(Deserialize)]
pub struct DepParams {
    pub station: Option<String>,
    pub quay: Option<String>,
    pub time: Option<Moment>,
    pub limit: Option<usize>,
}

async fn departures(State(app): S, Q(p): Q<DepParams>) -> Result<Json<json::DeparturesResponse>, ApiError> {
    departures_of(&app, p).map(Json)
}

pub fn departures_of(app: &App, p: DepParams) -> Result<json::DeparturesResponse, ApiError> {
    let tt = &app.tt;
    let (station, stops): (StationIdx, Vec<StopIdx>) = if let Some(q) = &p.quay {
        let stops = app.quays_of(q);
        let first = *stops.first().ok_or_else(|| bad("unknown quay"))?;
        (tt.stops[first as usize].station, stops)
    } else if let Some(id) = &p.station {
        let st = app.station_ids.get(id.as_str()).copied().or_else(|| liveapi::station_of(app, id)).ok_or_else(|| bad("unknown station"))?;
        (st, tt.stations[st as usize].stops.clone())
    } else {
        return Err(bad("station or quay is required"));
    };
    let (date, secs) = p.time.unwrap_or_else(Moment::now).service_time();
    let live_arc = app.live_view();
    let live = live_arc.as_deref();
    let limit = p.limit.unwrap_or(40).clamp(1, 200);
    let evs = app.router.departures(&stops, date, secs, limit, live);
    let departures = evs
        .iter()
        .map(|e| {
            let t = &tt.trips[e.trip as usize];
            let pstops = tt.pattern_stops(t.pattern);
            let tl = live.and_then(|l| l.trip(e.date, e.trip));
            let actual = tl.and_then(|l| l.quay.get(e.pos as usize).copied()).filter(|&q| q != NONE && q != e.stop);
            let number = tt.str(t.short_name);
            json::Departure {
                line: app.line_badge(e.trip),
                headsign: tt.str(t.headsign).to_string(),
                number: (!number.is_empty()).then(|| number.to_string()),
                trip_id: tt.trip_gtfs_id(e.trip).to_string(),
                service_date: time::fmt_date(e.date),
                seq: e.pos,
                dep: time::to_unix(date, e.dep),
                live: tl.is_some(),
                delay_s: tl.map(|_| e.live_dep - e.dep),
                cancelled: e.cancelled,
                quay_id: tt.stops[actual.unwrap_or(e.stop) as usize].gtfs_id.clone(),
                planned_label: actual.map(|_| tt.stops[e.stop as usize].label.clone()),
                towards: pstops.get(e.pos as usize + 1).map(|&n| tt.stations[tt.stops[n as usize].station as usize].name.clone()),
                bearing: pstops.get(e.pos as usize + 1).map(|&n| tt.stops[e.stop as usize].pos.bearing_deg(&tt.stops[n as usize].pos).round()),
                headway_s: (t.flags & TRIP_FREQUENCY != 0).then_some(t.headway_s),
            }
        })
        .collect::<Vec<_>>();
    let mut departures = departures;
    if let Some(l) = live.filter(|l| !l.extras().is_empty()) {
        // Extra journeys leaving here before the last departure listed (or within two hours).
        let from = time::to_unix(date, secs);
        let until = if departures.len() >= limit { departures.last().map(|d| d.dep + d.delay_s.unwrap_or(0) as i64).unwrap_or(from) } else { from + 7200 };
        departures.extend(liveapi::extra_departures(app, l, &stops, from, until));
        departures.sort_by_key(|d| d.dep + d.delay_s.unwrap_or(0) as i64);
    }
    Ok(json::DeparturesResponse {
        station: app.station_place(station),
        quays: tt.stations[station as usize].stops.iter().map(|&s| app.quay(s)).collect(),
        departures,
        realtime: live.is_some(),
    })
}

#[derive(Deserialize)]
struct TripParams {
    id: String,
    date: String,
}

#[derive(Deserialize)]
struct TripTime {
    t: Option<Moment>,
}

async fn trip(State(app): S, Q(p): Q<TripParams>, Q(at): Q<TripTime>) -> Result<Json<json::TripResponse>, ApiError> {
    trip_of(&app, p.id, &p.date, at.t).map(Json)
}

pub fn trip_of(app: &App, id: String, date: &str, t: Option<Moment>) -> Result<json::TripResponse, ApiError> {
    let tt = &app.tt;
    let now = t.unwrap_or_else(Moment::now).unix();
    let live_arc = app.live_view();
    let date = time::parse_date(date).ok_or_else(|| bad("date must be YYYY-MM-DD"))?;
    if id.starts_with("extra:") {
        let x = live_arc
            .as_deref()
            .and_then(|l| l.extra(&id))
            .filter(|x| x.date == date)
            .ok_or_else(|| ApiError(StatusCode::NOT_FOUND, "unknown or expired extra journey".into()))?;
        return Ok(extra_trip(app, x, now));
    }
    let trip = app.router.find_trip(&id).ok_or_else(|| ApiError(StatusCode::NOT_FOUND, "unknown trip".into()))?;
    if !tt.trip_active(trip, date) {
        return Err(ApiError(StatusCode::NOT_FOUND, "the trip does not run on that date".into()));
    }
    let tl = live_arc.as_deref().and_then(|l| l.trip(date, trip));
    let run = liveapi::Run::of_trip(app, trip, date, tl);
    let t = &tt.trips[trip as usize];
    let n = tt.pattern_stops(t.pattern).len();
    let calls: Vec<json::StopCall> = (0..n).map(|pos| app.stop_call(trip, date, pos, tl)).collect();
    let number = tt.str(t.short_name);
    let (path, path_at, straight_hops) = liveapi::run_path(app, &run, 0, n.saturating_sub(1)).unwrap_or_default();
    Ok(json::TripResponse {
        trip_id: id,
        service_date: time::fmt_date(date),
        line: app.line_badge(trip),
        headsign: tt.str(t.headsign).to_string(),
        number: (!number.is_empty()).then(|| number.to_string()),
        geometry: calls.iter().map(|c| [c.quay.lon, c.quay.lat]).collect(),
        path,
        path_at,
        straight_hops,
        calls,
        live: App::live_state(tl),
        cancelled: tl.map(|l| l.cancelled).unwrap_or(false),
        headway_s: (t.flags & TRIP_FREQUENCY != 0).then_some(t.headway_s),
        live_info: liveapi::live_info(&run.facts, liveapi::feed_age(app), now),
        position: liveapi::position(app, &run, now),
        extra: false,
    })
}

/// `/api/trip` for a journey that is not in the timetable.
fn extra_trip(app: &App, x: &ExtraTrip, now: i64) -> json::TripResponse {
    let run = liveapi::Run::of_extra(x);
    let calls: Vec<json::StopCall> = run
        .calls
        .iter()
        .enumerate()
        .map(|(i, c)| {
            let x = &x.calls[i];
            json::StopCall {
                seq: i as u16,
                quay: app.quay(c.stop),
                arr: c.arr.map(|a| x.aimed_arr.unwrap_or(a)),
                dep: c.dep.map(|d| x.aimed_dep.unwrap_or(d)),
                arr_delay_s: c.arr.zip(x.aimed_arr).map(|(a, s)| (a - s) as i32),
                dep_delay_s: c.dep.zip(x.aimed_dep).map(|(d, s)| (d - s) as i32),
                planned_label: None,
                skipped: c.skipped,
                on_request: false,
                live: true,
            }
        })
        .collect();
    let (path, path_at, straight_hops) = liveapi::run_path(app, &run, 0, calls.len().saturating_sub(1)).unwrap_or_default();
    json::TripResponse {
        trip_id: x.id.clone(),
        service_date: time::fmt_date(x.date),
        line: liveapi::extra_badge(x),
        headsign: x.headsign.clone(),
        number: None,
        geometry: calls.iter().map(|c| [c.quay.lon, c.quay.lat]).collect(),
        path,
        path_at,
        straight_hops,
        calls,
        live: if x.observed_pos >= 0 { "observed" } else { "predicted" },
        cancelled: x.cancelled,
        headway_s: None,
        live_info: liveapi::live_info(&run.facts, liveapi::feed_age(app), now),
        position: liveapi::position(app, &run, now),
        extra: true,
    }
}

// ------------------------------------------------------------------ vehicles

async fn vehicles(State(app): S, Q(p): Q<BboxParams>) -> Result<Json<json::VehiclesResponse>, ApiError> {
    vehicles_of(app, parse_bbox(&p.bbox)?, p.t).await.map(Json)
}

/// A box not too large to list the vehicles in.
pub fn vehicle_box(bbox: BBox) -> Result<BBox, ApiError> {
    if bbox.min.dist_m(&bbox.max) > 120_000.0 {
        return Err(bad("bbox too large"));
    }
    Ok(bbox)
}

pub async fn vehicles_of(app: Arc<App>, bbox: BBox, t: Option<Moment>) -> Result<json::VehiclesResponse, ApiError> {
    let bbox = vehicle_box(bbox)?;
    let t = t.unwrap_or_else(Moment::now).unix();
    let a = app.clone();
    liveapi::run_heavy(&app.heavy, move || liveapi::vehicles(&a, &bbox, t)).await.ok_or_else(|| ApiError(StatusCode::SERVICE_UNAVAILABLE, "try again".into()))
}

#[derive(Deserialize)]
struct StreamParams {
    bbox: String,
}

async fn stream(State(app): S, Q(p): Q<StreamParams>) -> Result<Response, ApiError> {
    use axum::response::sse::{KeepAlive, Sse};
    use futures_util::StreamExt;
    let bbox = vehicle_box(parse_bbox(&p.bbox)?)?;
    let Some(slot) = liveapi::StreamSlot::take(&app) else {
        return Err(ApiError(StatusCode::SERVICE_UNAVAILABLE, "too many open streams; poll /api/vehicles".into()));
    };
    let events = liveapi::stream(app, bbox, slot).map(|body| {
        use axum::response::sse::Event;
        Ok::<_, std::convert::Infallible>(Event::default().event("vehicles").json_data(&body).unwrap_or_else(|_| Event::default().comment("error")))
    });
    let sse = Sse::new(events).keep_alive(KeepAlive::new().interval(std::time::Duration::from_secs(15)).text("ping"));
    Ok(([(header::CACHE_CONTROL, "no-cache"), (header::HeaderName::from_static("x-accel-buffering"), "no")], sse).into_response())
}

#[derive(Deserialize, Default)]
pub struct DueParams {
    pub quay: Option<String>,
    pub station: Option<String>,
    pub lat: Option<f64>,
    pub lon: Option<f64>,
    pub radius: Option<f32>,
    pub t: Option<Moment>,
    pub before: Option<i64>,
    pub after: Option<i64>,
    pub limit: Option<usize>,
    /// The rider's stop (as `station`): each entry says whether it calls there (`servesTo`).
    pub to: Option<String>,
}

async fn due(State(app): S, Q(p): Q<DueParams>) -> Result<Json<json::DueResponse>, ApiError> {
    due_of(&app, p).map(Json)
}

pub fn due_of(app: &App, p: DueParams) -> Result<json::DueResponse, ApiError> {
    let tt = &app.tt;
    let stops: Vec<StopIdx> = if let Some(q) = &p.quay {
        let stops = app.quays_of(q);
        if stops.is_empty() {
            return Err(bad("unknown quay"));
        }
        stops
    } else if let Some(id) = &p.station {
        let st = liveapi::station_of(app, id).ok_or_else(|| bad("unknown station"))?;
        tt.stations[st as usize].stops.clone()
    } else if let (Some(lat), Some(lon)) = (p.lat, p.lon) {
        if !valid_lat(lat) || !lon.is_finite() || lon.abs() > 180.0 {
            return Err(bad("lat/lon out of range"));
        }
        let here = LatLon::from_deg(lat, lon);
        let r = p.radius.filter(|r| r.is_finite()).unwrap_or(150.0).clamp(10.0, 400.0);
        let mut v = Vec::new();
        app.stop_grid.around(here, r, |s| {
            if tt.stops[s as usize].pos.dist_m(&here) <= r {
                v.push(s);
            }
        });
        v
    } else {
        return Err(bad("quay, station or lat+lon is required"));
    };
    let q = liveapi::DueQuery {
        stops,
        t: p.t.unwrap_or_else(Moment::now).unix(),
        before: p.before.unwrap_or(120).clamp(0, 3600),
        after: p.after.unwrap_or(900).clamp(0, 7200),
        limit: p.limit.unwrap_or(30).clamp(1, 200),
        to: match &p.to {
            Some(id) => Some(liveapi::station_of(app, id).ok_or_else(|| bad("unknown station in to"))?),
            None => None,
        },
    };
    Ok(liveapi::due(app, &q))
}

#[derive(Deserialize)]
pub struct IdentifyParams {
    pub lat: f64,
    pub lon: f64,
    pub t: Option<Moment>,
    #[serde(default)]
    pub line: String,
    #[serde(default)]
    pub headsign: String,
    pub bearing: Option<f32>,
    pub radius: Option<f32>,
    pub quay: Option<String>,
}

async fn identify(State(app): S, Q(p): Q<IdentifyParams>) -> Result<Json<json::IdentifyResponse>, ApiError> {
    identify_of(app, p).await.map(Json)
}

pub async fn identify_of(app: Arc<App>, p: IdentifyParams) -> Result<json::IdentifyResponse, ApiError> {
    if !valid_lat(p.lat) || !p.lon.is_finite() || p.lon.abs() > 180.0 {
        return Err(bad("lat/lon out of range"));
    }
    if p.line.len() > 40 || p.headsign.len() > 200 {
        return Err(bad("line or headsign too long"));
    }
    let stops = match &p.quay {
        Some(q) => {
            let s = app.quays_of(q);
            if s.is_empty() {
                return Err(bad("unknown quay"));
            }
            Some(s)
        }
        None => None,
    };
    let q = crate::identify::IdentifyQuery {
        pos: LatLon::from_deg(p.lat, p.lon),
        t: p.t.unwrap_or_else(Moment::now).unix(),
        line: p.line,
        headsign: p.headsign,
        bearing: p.bearing.filter(|b| b.is_finite()).map(|b| b.rem_euclid(360.0)),
        radius: p.radius.filter(|r| r.is_finite()).unwrap_or(120.0).clamp(20.0, 400.0),
        stops,
    };
    let a = app.clone();
    liveapi::run_heavy(&app.heavy, move || crate::identify::identify(&a, &q)).await.ok_or_else(|| ApiError(StatusCode::SERVICE_UNAVAILABLE, "try again".into()))
}

#[derive(Deserialize)]
pub struct MatchParams {
    pub from: String,
    pub dep: Moment,
    pub to: Option<String>,
    pub arr: Option<Moment>,
    #[serde(default)]
    pub line: String,
    #[serde(default)]
    pub number: String,
}

async fn match_trip(State(app): S, Q(p): Q<MatchParams>) -> Result<Json<json::MatchResponse>, ApiError> {
    match_of(&app, p).map(Json)
}

pub fn match_of(app: &App, p: MatchParams) -> Result<json::MatchResponse, ApiError> {
    let from = liveapi::station_of(app, &p.from).ok_or_else(|| bad("unknown station"))?;
    let to = match &p.to {
        Some(t) => Some(liveapi::station_of(app, t).ok_or_else(|| bad("unknown station"))?),
        None => None,
    };
    let (dep, arr) = (p.dep.unix(), p.arr.map(Moment::unix));
    Ok(liveapi::match_trip(app, &liveapi::MatchQuery { from, dep, to, arr, line: &p.line, number: &p.number }))
}

// ------------------------------------------------------------------ planning

async fn plan(State(app): S, Json(req): Json<json::PlanRequest>) -> Result<Json<json::PlanResponse>, ApiError> {
    plan_of(app, req).await.map(Json)
}

pub async fn plan_of(app: Arc<App>, req: json::PlanRequest) -> Result<json::PlanResponse, ApiError> {
    let res = tokio::task::spawn_blocking(move || app.plan(&req)).await.map_err(|e| ApiError(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?;
    res.map_err(bad)
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReachRequest {
    pub from: json::PlaceRef,
    #[serde(default)]
    pub options: json::PlanOptions,
}

/// POST /api/reach {from, options} → `{"stops": [[quay id, seconds], …]}`: the boarding points a journey planned
/// from (or to) this place may walk to within `options.maxWalkMin`, with the seconds it counts for each (the 30 s
/// access buffer included). For comparing builds of the engine (`kante/tools/compare`).
async fn reach(State(app): S, Json(req): Json<ReachRequest>) -> Result<Json<serde_json::Value>, ApiError> {
    reach_of(app, req).await.map(|stops| Json(serde_json::json!({ "stops": stops })))
}

/// The boarding points within reach: [quay id, seconds, how: station | point | door | line].
pub async fn reach_of(app: Arc<App>, req: ReachRequest) -> Result<Vec<(String, time::Secs, &'static str)>, ApiError> {
    let res = tokio::task::spawn_blocking(move || -> Result<Vec<(String, time::Secs, &'static str)>, String> {
        let profile = crate::plan::profile_from(&req.options);
        let ep = app.resolve(&req.from)?;
        let max_s = (req.options.max_walk_min.clamp(1.0, 90.0) * 60.0) as time::Secs;
        let r = app.reach(&ep, &profile, max_s, false);
        // [quay id, seconds, how: station | point | door | line]
        Ok(r.stops.iter().map(|&(s, t)| (app.tt.stops[s as usize].gtfs_id.clone(), t, r.via.get(&s).copied().unwrap_or(""))).collect())
    })
    .await
    .map_err(|e| ApiError(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?;
    res.map_err(bad)
}

async fn walk(State(app): S, Json(req): Json<json::WalkRequest>) -> Result<Json<json::WalkLeg>, ApiError> {
    walk_of(app, req).await.map(Json)
}

pub async fn walk_of(app: Arc<App>, req: json::WalkRequest) -> Result<json::WalkLeg, ApiError> {
    let res = tokio::task::spawn_blocking(move || app.walk_direct(&req)).await.map_err(|e| ApiError(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?;
    res.map_err(bad)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::moment::now_unix;
    use kante_core::time::Date;

    /// An engine whose timetable has one station (`st`, with the quay `q`) and nothing calling there.
    fn app() -> Router {
        let today: Date = time::from_unix(now_unix()).0;
        let pos = LatLon::from_deg(46.949, 7.439);
        let tt = Timetable {
            start_date: today - 1,
            n_days: 3,
            service_words: 1,
            strings: vec![String::new()],
            stations: vec![Station { gtfs_id: "st".into(), name: "Bern".into(), pos, didok: 0, stops: vec![0], weight: 1, modes: 0 }],
            stops: vec![Stop {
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
            }],
            stop_pattern_off: vec![0, 0],
            ..Timetable::default()
        };
        routes(Arc::new(App::bare(tt)))
    }

    /// The status of the answer and its body.
    async fn send(req: axum::http::Request<axum::body::Body>) -> (StatusCode, String) {
        use http_body_util::BodyExt;
        use tower::ServiceExt;
        let res = app().oneshot(req).await.unwrap();
        let status = res.status();
        (status, String::from_utf8(res.into_body().collect().await.unwrap().to_bytes().to_vec()).unwrap())
    }

    async fn get(uri: &str) -> (StatusCode, String) {
        send(axum::http::Request::get(uri).body(axum::body::Body::empty()).unwrap()).await
    }

    async fn post(uri: &str, body: &serde_json::Value) -> (StatusCode, String) {
        send(axum::http::Request::post(uri).header("content-type", "application/json").body(body.to_string().into()).unwrap()).await
    }

    /// Refused as a client's mistake, because of the time.
    fn refused_for_time((status, body): (StatusCode, String)) -> bool {
        status.is_client_error() && body.contains("time out of range")
    }

    /// A time no request may ask about: far past the timetable, far before it, and the ends of i64. (Departures
    /// asked for the first of these panicked in `time::from_unix`.)
    fn far_times() -> [i64; 5] {
        [99_999_999_999_999, now_unix() + 500 * 86_400, -99_999_999_999_999, i64::MAX, i64::MIN]
    }

    #[tokio::test]
    async fn departures_at_a_time_out_of_range_are_refused() {
        assert_eq!(get("/api/departures?station=st").await.0, StatusCode::OK);
        assert_eq!(get(&format!("/api/departures?station=st&time={}", now_unix())).await.0, StatusCode::OK);
        for t in far_times() {
            for uri in [format!("/api/departures?station=st&time={t}"), format!("/api/departures?quay=q&time={t}")] {
                let got = get(&uri).await;
                assert_eq!(got.0, StatusCode::BAD_REQUEST, "{uri}");
                assert!(refused_for_time(got), "{uri}");
            }
        }
    }

    #[tokio::test]
    async fn no_endpoint_takes_a_time_out_of_range() {
        let now = now_unix();
        let from = serde_json::json!({ "lat": 46.949, "lon": 7.439 });
        let to = serde_json::json!({ "lat": 46.95, "lon": 7.44 });
        for t in far_times() {
            for uri in [
                format!("/api/trip?id=x&date=2026-01-01&t={t}"),
                format!("/api/vehicles?bbox=7.43,46.94,7.44,46.95&t={t}"),
                format!("/api/due?station=st:st&t={t}"),
                format!("/api/identify?lat=46.949&lon=7.439&t={t}"),
                format!("/api/match?from=st:st&dep={t}"),
                format!("/api/match?from=st:st&dep={now}&arr={t}"),
            ] {
                assert!(refused_for_time(get(&uri).await), "{uri}");
            }
            for (uri, body) in [
                ("/api/plan", serde_json::json!({ "from": from, "to": to, "time": t })),
                ("/api/plan", serde_json::json!({ "from": from, "to": to, "time": t, "arriveBy": true })),
                ("/api/plan", serde_json::json!({ "from": from, "to": to, "page": format!("l:{t}") })),
                ("/api/plan", serde_json::json!({ "from": from, "to": to, "page": format!("e:{t}") })),
                ("/api/walk", serde_json::json!({ "from": from, "to": to, "time": t })),
            ] {
                assert!(refused_for_time(post(uri, &body).await), "{uri} {body}");
            }
        }
        // the same requests at a time within range are answered (or refused for something else)
        for uri in [
            format!("/api/vehicles?bbox=7.43,46.94,7.44,46.95&t={now}"),
            format!("/api/due?station=st:st&t={now}"),
            format!("/api/identify?lat=46.949&lon=7.439&t={now}"),
            format!("/api/match?from=st:st&dep={now}&arr={}", now + 3600),
        ] {
            assert_eq!(get(&uri).await.0, StatusCode::OK, "{uri}");
        }
        assert!(!refused_for_time(get(&format!("/api/trip?id=x&date=2026-01-01&t={now}")).await));
        for page in [format!("l:{now}"), format!("e:{now}")] {
            assert!(!refused_for_time(post("/api/plan", &serde_json::json!({ "from": from, "to": to, "page": page })).await));
        }
        assert!(!refused_for_time(post("/api/plan", &serde_json::json!({ "from": from, "to": to, "time": now })).await));
        assert!(!refused_for_time(post("/api/walk", &serde_json::json!({ "from": from, "to": to, "time": now })).await));
    }
}
