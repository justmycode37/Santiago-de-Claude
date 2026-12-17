//! gRPC / gRPC-Web service (`kante/proto/kante/v1/engine.proto`), request validation, and `Finite` codec.

use crate::moment::Moment;
use crate::pb::{self, engine_server::Engine};
use crate::shares::{self, Shares};
use crate::state::App;
use crate::{formation, identify, liveapi, wire};
use axum::http::StatusCode;
use kante_core::geo::{BBox, LatLon};
use kante_core::time;
use kante_core::*;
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

pub struct ApiError(pub StatusCode, pub String);

fn bad(msg: impl Into<String>) -> ApiError {
    ApiError(StatusCode::BAD_REQUEST, msg.into())
}

fn failed() -> ApiError {
    ApiError(StatusCode::INTERNAL_SERVER_ERROR, "the request failed".into())
}

fn valid_lat(lat: f64) -> bool {
    lat.is_finite() && (-85.0..=85.0).contains(&lat)
}

fn release() -> Option<String> {
    static RELEASE: std::sync::OnceLock<Option<String>> = std::sync::OnceLock::new();
    RELEASE.get_or_init(|| std::env::current_exe().ok()?.parent()?.file_name()?.to_str().map(str::to_string)).clone()
}

pub fn features(app: &App) -> Vec<&'static str> {
    let mut f = vec!["match", "due", "stream", "extras", "gtfs-rt", "identify", "quay-sloid", "hills", "formation", "formation-stops", "departures-top-up"];
    if app.occupancy.read().loaded() {
        f.push("occupancy");
    }
    if app.walks_abroad {
        f.push("walks-abroad");
    }
    let sources = app.search.as_ref().map_or(&[][..], |s| s.sources());
    if app.search.as_ref().is_some_and(|s| s.has_tags()) && sources.iter().any(|s| s == "liechtenstein") {
        f.extend(["search-tags", "reverse-poi"]);
    }
    if sources.iter().any(|s| s == "register") {
        f.push("search-register");
    }
    if sources.iter().any(|s| s == "names") && sources.iter().any(|s| s == "localities") {
        f.push("search-names");
    }
    if sources.iter().any(|s| s == "pictures") {
        f.push("search-pictures");
    }
    f
}

pub fn onboard_of(app: &App, ob: &wire::OnboardRef) -> Result<(TripIdx, time::Date), ApiError> {
    let s = ob.service_date.as_bytes();
    let well_formed = match s.len() {
        8 => s.iter().all(u8::is_ascii_digit),
        10 => s.iter().enumerate().all(|(i, c)| if i == 4 || i == 7 { *c == b'-' } else { c.is_ascii_digit() }),
        _ => false,
    };
    let date = time::parse_date(&ob.service_date).filter(|_| well_formed).ok_or_else(|| bad("serviceDate must be YYYY-MM-DD"))?;
    Moment::try_from(i64::from(date) * 86_400 + 43_200).map_err(|e| bad(e.to_string()))?;
    let trip = app.router.find_trip(&ob.trip_id).ok_or_else(|| ApiError(StatusCode::NOT_FOUND, "unknown trip".into()))?;
    if !app.tt.trip_active(trip, date) {
        return Err(ApiError(StatusCode::NOT_FOUND, "the trip does not run on that date".into()));
    }
    Ok((trip, date))
}

fn middle(b: &BBox) -> LatLon {
    LatLon { lat: ((b.min.lat as i64 + b.max.lat as i64) / 2) as i32, lon: ((b.min.lon as i64 + b.max.lon as i64) / 2) as i32 }
}

fn bbox_of(v: &[f64]) -> Result<BBox, ApiError> {
    if v.len() != 4 || v[0] > v[2] || v[1] > v[3] || !v.iter().all(|x| x.is_finite()) || !valid_lat(v[1]) || !valid_lat(v[3]) || v[0] < -180.0 || v[2] > 180.0 {
        return Err(bad("bbox must be west,south,east,north"));
    }
    Ok(BBox::from_deg(v[1], v[0], v[3], v[2]))
}

fn vehicle_box(bbox: BBox) -> Result<BBox, ApiError> {
    if bbox.min.dist_m(&bbox.max) > 120_000.0 {
        return Err(bad("bbox too large"));
    }
    Ok(bbox)
}

fn fallback_station_search(app: &App, q: &str, near: Option<LatLon>, limit: usize) -> Vec<pb::Place> {
    let q = text::normalize(q);
    if q.is_empty() {
        return vec![];
    }
    let tokens: Vec<&str> = q.split(' ').collect();
    let mut hits: Vec<(f32, u32)> = Vec::new();
    for (i, name) in app.station_norm.iter().enumerate() {
        if !tokens.iter().all(|t| name.split(' ').any(|w| w.starts_with(t))) {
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

fn board_of(app: &App, station: Option<&str>, quay: Option<&str>) -> Result<(StationIdx, Vec<StopIdx>), ApiError> {
    let tt = &app.tt;
    Ok(if let Some(q) = quay {
        let stops = app.quays_of(q);
        let first = *stops.first().ok_or_else(|| bad("unknown quay"))?;
        (tt.stops[first as usize].station, stops)
    } else if let Some(id) = station {
        let st = app.station_ids.get(id).copied().or_else(|| liveapi::station_of(app, id)).ok_or_else(|| bad("unknown station"))?;
        (st, tt.stations[st as usize].stops.clone())
    } else {
        return Err(bad("station or quay is required"));
    })
}

fn board(app: &App, is_station: bool, time: Option<Moment>, limit: Option<usize>, top_up: Option<usize>, (station, stops): (StationIdx, Vec<StopIdx>)) -> pb::DeparturesResponse {
    let tt = &app.tt;
    let at = time.unwrap_or_else(Moment::now);
    let (date, secs) = at.service_time();
    let live_arc = app.live_view();
    let live = live_arc.as_deref();
    let limit = limit.unwrap_or(40).clamp(1, 200);
    let mut departures: Vec<pb::Departure> = app
        .router
        .departures(&stops, date, secs, limit, live)
        .iter()
        .map(|e| {
            let t = &tt.trips[e.trip as usize];
            let pstops = tt.pattern_stops(t.pattern);
            let tl = live.and_then(|l| l.trip(e.date, e.trip));
            let actual = tl.map(|l| l.quay_at(e.pos as usize)).filter(|&q| q != NONE && q != e.stop);
            let number = tt.str(t.short_name);
            let aimed = time::to_unix(date, e.dep);
            let exp = time::to_unix(date, if tl.is_some() { e.live_dep } else { e.dep });
            pb::Departure {
                line: Some(app.line_badge(e.trip)),
                headsign: tt.str(t.headsign).to_string(),
                number: (!number.is_empty()).then(|| number.to_string()),
                trip_id: tt.trip_gtfs_id(e.trip).to_string(),
                service_date: time::fmt_date(e.date),
                seq: e.pos.into(),
                dep: wire::ts(exp),
                aimed_dep: Some(wire::ts(aimed)),
                live: tl.is_some(),
                cancelled: e.cancelled,
                quay_id: tt.stops[actual.unwrap_or(e.stop) as usize].gtfs_id.clone(),
                planned_label: actual.map(|_| tt.stops[e.stop as usize].label.clone()),
                towards: pstops.get(e.pos as usize + 1).map(|&n| tt.stations[tt.stops[n as usize].station as usize].name.clone()),
                bearing: pstops.get(e.pos as usize + 1).map(|&n| tt.stops[e.stop as usize].pos.bearing_deg(&tt.stops[n as usize].pos).round()),
                headway_s: (t.flags & TRIP_FREQUENCY != 0).then_some(u32::from(t.headway_s)),
            }
        })
        .collect();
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

fn trip_of(app: &App, id: String, date: &str, t: Option<Moment>) -> Result<pb::Trip, ApiError> {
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
        let run = liveapi::Run::of_extra(x);
        let calls: Vec<pb::StopCall> = run
            .calls
            .iter()
            .enumerate()
            .map(|(i, c)| {
                let xc = &x.calls[i];
                wire::stop_call(
                    i as u16,
                    app.quay(c.stop),
                    c.arr.map(|a| xc.aimed_arr.unwrap_or(a)),
                    c.dep.map(|d| xc.aimed_dep.unwrap_or(d)),
                    c.arr.zip(xc.aimed_arr).map(|(a, s)| (a - s) as i32),
                    c.dep.zip(xc.aimed_dep).map(|(d, s)| (d - s) as i32),
                    None,
                    c.skipped,
                    false,
                    true,
                    None,
                )
            })
            .collect();
        let geometry = wire::polyline(calls.iter().filter_map(|c| c.quay.as_ref()?.pos).map(|p| (p.lat_e7, p.lon_e7)));
        let (path, path_at, straight_hops) = liveapi::run_path(app, &run, 0, calls.len().saturating_sub(1)).unwrap_or_default();
        return Ok(pb::Trip {
            trip_id: x.id.clone(),
            service_date: time::fmt_date(x.date),
            line: Some(liveapi::extra_badge(x)),
            headsign: x.headsign.clone(),
            number: None,
            calls,
            geometry,
            path,
            path_at,
            straight_hops,
            live: (if x.observed_pos >= 0 { pb::LiveState::Observed } else { pb::LiveState::Predicted }) as i32,
            cancelled: x.cancelled,
            headway_s: None,
            live_info: Some(liveapi::live_info(&run.facts, liveapi::feed_age(app), now)),
            position: liveapi::position(app, &run, now),
            extra: true,
        });
    }
    let trip = app.router.find_trip(&id).ok_or_else(|| ApiError(StatusCode::NOT_FOUND, "unknown trip".into()))?;
    if !tt.trip_active(trip, date) {
        return Err(ApiError(StatusCode::NOT_FOUND, "the trip does not run on that date".into()));
    }
    let tl = live_arc.as_deref().and_then(|l| l.trip(date, trip));
    let run = liveapi::Run::of_trip(app, trip, date, tl);
    let tr = &tt.trips[trip as usize];
    let n = tt.pattern_stops(tr.pattern).len();
    let calls: Vec<pb::StopCall> = (0..n).map(|pos| app.stop_call(trip, date, pos, tl)).collect();
    let geometry = wire::polyline(calls.iter().filter_map(|c| c.quay.as_ref()?.pos).map(|p| (p.lat_e7, p.lon_e7)));
    let number = tt.str(tr.short_name);
    let (path, path_at, straight_hops) = liveapi::run_path(app, &run, 0, n.saturating_sub(1)).unwrap_or_default();
    Ok(pb::Trip {
        trip_id: id,
        service_date: time::fmt_date(date),
        line: Some(app.line_badge(trip)),
        headsign: tt.str(tr.headsign).to_string(),
        number: (!number.is_empty()).then(|| number.to_string()),
        calls,
        geometry,
        path,
        path_at,
        straight_hops,
        live: App::live_state_pb(tl) as i32,
        cancelled: tl.is_some_and(|l| l.cancelled),
        headway_s: (tr.flags & TRIP_FREQUENCY != 0).then_some(u32::from(tr.headway_s)),
        live_info: Some(liveapi::live_info(&run.facts, liveapi::feed_age(app), now)),
        position: liveapi::position(app, &run, now),
        extra: false,
    })
}

// ------------------------------------------------------------------ gRPC service & Finite codec

pub struct Service {
    app: Arc<App>,
    shares: Arc<Shares>,
}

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

fn refused(e: ApiError) -> Status {
    status_of(e.0, e.1)
}

fn at(t: u32) -> Result<Moment, Status> {
    Moment::try_from(i64::from(t)).map_err(|e| Status::invalid_argument(e.to_string()))
}

fn at_opt(t: Option<u32>) -> Result<Option<Moment>, Status> {
    t.map(at).transpose()
}

fn in_timetable(tt: &kante_core::Timetable, t: Moment) -> Result<(), Status> {
    let (day, secs) = t.service_time();
    if day < tt.start_date || day > tt.end_date() + 1 || (day == tt.end_date() + 1 && secs >= NIGHT_AFTER_S) {
        let (from, to, day) = (time::fmt_date(tt.start_date), time::fmt_date(tt.end_date()), time::fmt_date(day));
        return Err(Status::out_of_range(format!("no timetable for {day}: it runs from {from} to {to}")));
    }
    Ok(())
}

pub trait Finite {
    fn finite(&mut self) {}
}

fn finite(v: &mut Option<f32>) {
    if v.is_some_and(|v| !v.is_finite()) {
        *v = None;
    }
}

macro_rules! no_floats {
    ($($t:ident),*) => { $(impl Finite for pb::$t {})* };
}
no_floats!(MetaRequest, SearchRequest, ReverseRequest, DeparturesRequest, TripRequest, FormationRequest, VehiclesRequest, StreamVehiclesRequest, MatchRequest, GetShareRequest);

impl Finite for pb::PlanOptions {
    fn finite(&mut self) {
        finite(&mut self.walk_speed);
        finite(&mut self.max_walk_min);
    }
}
impl Finite for pb::PlaceRef {
    fn finite(&mut self) {
        finite(&mut self.heading);
    }
}
impl<T: Finite> Finite for Option<T> {
    fn finite(&mut self) {
        if let Some(t) = self {
            t.finite();
        }
    }
}
impl Finite for pb::PlanRequest {
    fn finite(&mut self) {
        if let Some(pb::plan_request::Start::From(f)) = &mut self.start {
            f.finite();
        }
        self.to.finite();
        self.options.finite();
    }
}
impl Finite for pb::WalkRequest {
    fn finite(&mut self) {
        self.from.finite();
        self.to.finite();
        self.options.finite();
        finite(&mut self.limit_s);
    }
}
impl Finite for pb::ReachRequest {
    fn finite(&mut self) {
        self.from.finite();
        self.options.finite();
    }
}
impl Finite for pb::DueRequest {
    fn finite(&mut self) {
        finite(&mut self.radius);
    }
}
impl Finite for pb::IdentifyRequest {
    fn finite(&mut self) {
        finite(&mut self.bearing);
        finite(&mut self.radius);
    }
}
impl Finite for pb::SharedJourney {
    fn finite(&mut self) {
        self.options.finite();
    }
}

pub struct Codec<T, U>(tonic_prost::ProstCodec<T, U>);
impl<T, U> Default for Codec<T, U> {
    fn default() -> Self {
        Codec(tonic_prost::ProstCodec::default())
    }
}
impl<T, U> tonic::codec::Codec for Codec<T, U>
where
    T: prost::Message + Send + 'static,
    U: prost::Message + Default + Finite + Send + 'static,
{
    type Encode = T;
    type Decode = U;
    type Encoder = tonic_prost::ProstEncoder<T>;
    type Decoder = Decoder<U>;
    fn encoder(&mut self) -> Self::Encoder {
        self.0.encoder()
    }
    fn decoder(&mut self) -> Self::Decoder {
        Decoder(self.0.decoder())
    }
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
    fn buffer_settings(&self) -> tonic::codec::BufferSettings {
        self.0.buffer_settings()
    }
}

type VehicleStream = Pin<Box<dyn futures_util::Stream<Item = Result<pb::VehiclesResponse, Status>> + Send>>;

#[tonic::async_trait]
impl Engine for Service {
    async fn get_meta(&self, _: Request<pb::MetaRequest>) -> Result<Response<pb::Meta>, Status> {
        let (tt, b) = (&self.app.tt, &self.app.walk_bbox);
        Ok(Response::new(pb::Meta {
            feed_version: tt.feed_version.clone(),
            valid_from: time::fmt_date(tt.start_date),
            valid_to: time::fmt_date(tt.end_date()),
            walk_bbox: Some(pb::BBox { south_west: Some(wire::ll_of(b.min)), north_east: Some(wire::ll_of(b.max)) }),
            realtime: Some(self.app.live.read().meta.clone()),
            features: features(&self.app).into_iter().map(str::to_string).collect(),
            counts: Some(pb::Counts {
                stations: tt.stations.len() as u32,
                quays: tt.stops.len() as u32,
                trips: tt.trips.len() as u32,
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
            commit: BUILD_COMMIT.map(str::to_string),
            release: release(),
        }))
    }

    async fn search(&self, r: Request<pb::SearchRequest>) -> Result<Response<pb::SearchResponse>, Status> {
        let r = r.into_inner();
        let within = r.within.map(|b| bbox_of(&wire::bbox(Some(b)))).transpose().map_err(refused)?;
        let near = r.near.filter(|c| valid_lat(c.lat()) && c.lon().is_finite() && (-180.0..=180.0).contains(&c.lon())).map(pb::Coord::lat_lon);
        if !r.tags.is_empty() {
            let Some(idx) = self.app.search.as_ref().filter(|s| s.has_tags()) else {
                return Err(Status::invalid_argument("this engine's search index has no places by kind (no \"search-tags\" in its features)"));
            };
            if r.tags.len() > MAX_TAGS {
                return Err(Status::invalid_argument(format!("at most {MAX_TAGS} tags")));
            }
            let tags: Vec<&str> = r.tags.iter().map(String::as_str).map(str::trim).collect();
            if let Some(t) = tags.iter().find(|t| t.len() > 80 || t.split_once(':').is_none_or(|(k, v)| k.is_empty() || v.is_empty())) {
                return Err(Status::invalid_argument(format!("a tag is key:value (\"amenity:pharmacy\"), not {t:?}")));
            }
            let from = near.or_else(|| within.as_ref().map(middle)).ok_or_else(|| Status::invalid_argument("a search by tags needs near or within"))?;
            let limit = r.limit.map_or(10, |n| n as usize).clamp(1, TAG_LIMIT);
            let radius = r.radius_m.unwrap_or(TAG_RADIUS_M).clamp(1, TAG_RADIUS_MAX_M) as f32;
            let named = r.named.unwrap_or(0).min(TAG_LIMIT as u32) as usize;
            let results = idx.search_tags_named(&tags, &r.q, from, within, radius, limit, named).iter().map(|h| self.app.hit_place(h, near)).collect();
            return Ok(Response::new(pb::SearchResponse { results }));
        }
        let limit = r.limit.map_or(10, |n| n as usize).clamp(1, 30);
        let results = match (&self.app.search, within) {
            (Some(idx), Some(b)) => idx.search_within(&r.q, Some(near.unwrap_or_else(|| middle(&b))), Some(b), limit).iter().filter(|h| b.contains(&h.pos)).map(|h| self.app.hit_place(h, near)).collect(),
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
        let (lat, lon) = (pos.lat(), pos.lon());
        if !valid_lat(lat) || !lon.is_finite() || !(-180.0..=180.0).contains(&lon) {
            return Err(Status::invalid_argument("pos is not a coordinate"));
        }
        let (mut end, dist) = self.app.pinned(lat, lon, None).map_err(Status::invalid_argument)?;
        end.place.dist_m = dist;
        Ok(Response::new(end.place))
    }

    async fn plan(&self, r: Request<pb::PlanRequest>) -> Result<Response<pb::PlanResponse>, Status> {
        let req: wire::PlanRequest = r.into_inner().try_into().map_err(Status::invalid_argument)?;
        if req.page.is_none() && req.onboard.is_none() {
            in_timetable(&self.app.tt, req.time.unwrap_or_else(Moment::now))?;
        }
        if let Some(ob) = &req.onboard {
            onboard_of(&self.app, ob).map_err(refused)?;
        }
        let a = self.app.clone();
        liveapi::run_heavy(&self.app.plan_slots, move || a.plan(&req))
            .await
            .ok_or_else(|| refused(failed()))?
            .map(Response::new)
            .map_err(Status::invalid_argument)
    }

    async fn plan_walk(&self, r: Request<pb::WalkRequest>) -> Result<Response<pb::Walk>, Status> {
        let req: wire::WalkRequest = r.into_inner().try_into().map_err(Status::invalid_argument)?;
        let a = self.app.clone();
        liveapi::run_heavy(&self.app.plan_slots, move || a.walk_direct(&req))
            .await
            .ok_or_else(|| refused(failed()))?
            .map(Response::new)
            .map_err(Status::invalid_argument)
    }

    async fn reach(&self, r: Request<pb::ReachRequest>) -> Result<Response<pb::ReachResponse>, Status> {
        let r = r.into_inner();
        let (from, options): (wire::PlaceRef, wire::PlanOptions) = (r.from.map(Into::into).unwrap_or_default(), wire::options(r.options));
        let a = self.app.clone();
        let stops = liveapi::run_heavy(&self.app.plan_slots, move || -> Result<Vec<pb::ReachStop>, String> {
            let profile = crate::plan::profile_from(&options);
            let ep = a.resolve(&from)?;
            let max_s = (options.max_walk_min.clamp(1.0, 90.0) * 60.0) as time::Secs;
            let reach = a.reach(&ep, &profile, max_s, false);
            Ok(reach
                .stops
                .iter()
                .map(|&(s, secs)| pb::ReachStop { quay_id: a.tt.stops[s as usize].gtfs_id.clone(), secs, via: wire::reach_via(reach.via.get(&s).copied().unwrap_or("")) })
                .collect())
        })
        .await
        .ok_or_else(|| refused(failed()))?
        .map_err(Status::invalid_argument)?;
        Ok(Response::new(pb::ReachResponse { stops }))
    }

    async fn departures(&self, r: Request<pb::DeparturesRequest>) -> Result<Response<pb::DeparturesResponse>, Status> {
        use pb::departures_request::At;
        let r = r.into_inner();
        let (station, quay) = match r.at {
            Some(At::Station(s)) => (Some(s), None),
            Some(At::Quay(q)) => (None, Some(q)),
            None => (None, None),
        };
        let (time, limit, top_up) = (at_opt(r.time)?, r.limit.map(|n| n as usize), r.top_up.map(|n| n as usize));
        let at_st = board_of(&self.app, station.as_deref(), quay.as_deref()).map_err(refused)?;
        let (a, is_station) = (self.app.clone(), station.is_some());
        liveapi::run_heavy(&self.app.due_slots, move || board(&a, is_station, time, limit, top_up, at_st))
            .await
            .map(Response::new)
            .ok_or_else(|| Status::unavailable("try again"))
    }

    async fn get_trip(&self, r: Request<pb::TripRequest>) -> Result<Response<pb::Trip>, Status> {
        let r = r.into_inner();
        trip_of(&self.app, r.id, &r.date, at_opt(r.t)?).map(Response::new).map_err(refused)
    }

    async fn get_formation(&self, r: Request<pb::FormationRequest>) -> Result<Response<pb::Formation>, Status> {
        let r = r.into_inner();
        match formation::fetch(self.app.clone(), &r.evu, &r.date, &r.train).await {
            Ok(k) if k.status == StatusCode::OK => k.formation.as_deref().cloned().map(Response::new).ok_or_else(|| Status::unavailable("the Train Formation Service's answer is not JSON")),
            Ok(_) => Err(Status::not_found("no formation for this train")),
            Err((StatusCode::SERVICE_UNAVAILABLE, msg)) => Err(Status::failed_precondition(msg)),
            Err((status, msg)) => Err(status_of(status, msg)),
        }
    }

    async fn vehicles(&self, r: Request<pb::VehiclesRequest>) -> Result<Response<pb::VehiclesResponse>, Status> {
        let r = r.into_inner();
        let bbox = bbox_of(&wire::bbox(r.bbox)).and_then(vehicle_box).map_err(refused)?;
        let t = at_opt(r.t)?.unwrap_or_else(Moment::now).unix();
        let a = self.app.clone();
        liveapi::run_heavy(&self.app.heavy, move || liveapi::vehicles(&a, &bbox, t))
            .await
            .map(Response::new)
            .ok_or_else(|| Status::unavailable("try again"))
    }

    type StreamVehiclesStream = VehicleStream;

    async fn stream_vehicles(&self, r: Request<pb::StreamVehiclesRequest>) -> Result<Response<VehicleStream>, Status> {
        use futures_util::StreamExt;
        let bbox = bbox_of(&wire::bbox(r.into_inner().bbox)).and_then(vehicle_box).map_err(refused)?;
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
            Some(At::Quay(q)) => {
                let stops = self.app.quays_of(&q);
                if stops.is_empty() {
                    return Err(Status::invalid_argument("unknown quay"));
                }
                stops
            }
            Some(At::Station(id)) => {
                let st = liveapi::station_of(&self.app, &id).ok_or_else(|| Status::invalid_argument("unknown station"))?;
                self.app.tt.stations[st as usize].stops.clone()
            }
            Some(At::Near(c)) => {
                let (lat, lon) = (c.lat(), c.lon());
                if !valid_lat(lat) || !lon.is_finite() || lon.abs() > 180.0 {
                    return Err(Status::invalid_argument("lat/lon out of range"));
                }
                let (here, rad) = (LatLon::from_deg(lat, lon), r.radius.filter(|x| x.is_finite()).unwrap_or(150.0).clamp(10.0, 400.0));
                let mut v = Vec::new();
                self.app.stop_grid.around(here, rad, |s| {
                    if self.app.tt.stops[s as usize].pos.dist_m(&here) <= rad {
                        v.push(s);
                    }
                });
                v
            }
            None => return Err(Status::invalid_argument("quay, station or lat+lon is required")),
        };
        let to = r.to.as_deref().map(|id| liveapi::station_of(&self.app, id).ok_or_else(|| Status::invalid_argument("unknown station in to"))).transpose()?;
        let q = liveapi::DueQuery {
            stops,
            t,
            before: r.before.map_or(120, i64::from).clamp(0, 3600),
            after: r.after.map_or(900, i64::from).clamp(0, 7200),
            limit: r.limit.map_or(30, |n| n as usize).clamp(1, 200),
            to,
        };
        let a = self.app.clone();
        liveapi::run_heavy(&self.app.due_slots, move || liveapi::due(&a, &q))
            .await
            .map(Response::new)
            .ok_or_else(|| Status::unavailable("try again"))
    }

    async fn identify(&self, r: Request<pb::IdentifyRequest>) -> Result<Response<pb::IdentifyResponse>, Status> {
        let r = r.into_inner();
        let pos = r.pos.ok_or_else(|| Status::invalid_argument("pos is required"))?;
        let (lat, lon) = (pos.lat(), pos.lon());
        if !valid_lat(lat) || !lon.is_finite() || lon.abs() > 180.0 {
            return Err(Status::invalid_argument("lat/lon out of range"));
        }
        if r.line.len() > 40 || r.headsign.len() > 200 {
            return Err(Status::invalid_argument("line or headsign too long"));
        }
        let stops = r
            .quay
            .as_deref()
            .map(|q| {
                let s = self.app.quays_of(q);
                (!s.is_empty()).then_some(s).ok_or_else(|| Status::invalid_argument("unknown quay"))
            })
            .transpose()?;
        let q = identify::IdentifyQuery {
            pos: LatLon::from_deg(lat, lon),
            t: at_opt(r.t)?.unwrap_or_else(Moment::now).unix(),
            line: r.line,
            headsign: r.headsign,
            bearing: r.bearing.filter(|b| b.is_finite()).map(|b| b.rem_euclid(360.0)),
            radius: r.radius.filter(|x| x.is_finite()).unwrap_or(120.0).clamp(20.0, 400.0),
            stops,
        };
        let a = self.app.clone();
        liveapi::run_heavy(&self.app.heavy, move || identify::identify(&a, &q))
            .await
            .map(Response::new)
            .ok_or_else(|| Status::unavailable("try again"))
    }

    async fn r#match(&self, r: Request<pb::MatchRequest>) -> Result<Response<pb::MatchResponse>, Status> {
        let r = r.into_inner();
        let (dep, arr) = (at(r.dep)?.unix(), at_opt(r.arr)?.map(Moment::unix));
        let from = liveapi::station_of(&self.app, &r.from).ok_or_else(|| Status::invalid_argument("unknown station"))?;
        let to = r.to.as_deref().map(|t| liveapi::station_of(&self.app, t).ok_or_else(|| Status::invalid_argument("unknown station"))).transpose()?;
        let a = self.app.clone();
        liveapi::run_heavy(&self.app.due_slots, move || liveapi::match_trip(&a, &liveapi::MatchQuery { from, dep, to, arr, line: &r.line, number: &r.number }))
            .await
            .map(Response::new)
            .ok_or_else(|| Status::unavailable("try again"))
    }

    async fn save_share(&self, r: Request<pb::SharedJourney>) -> Result<Response<pb::SaveShareResponse>, Status> {
        let client = shares::client(&r.metadata().clone().into_headers());
        let s = r.into_inner().try_into().map_err(Status::invalid_argument)?;
        let (id, _) = shares::keep(&self.shares, s, &client).await.map_err(|(status, msg)| status_of(status, msg))?;
        Ok(Response::new(pb::SaveShareResponse { id, app: shares::app_of(&self.shares).to_string() }))
    }

    async fn get_share(&self, r: Request<pb::GetShareRequest>) -> Result<Response<pb::SharedJourney>, Status> {
        match shares::fetch(&self.shares, r.into_inner().id).await {
            Some(s) => Ok(Response::new(s.into())),
            None => Err(Status::not_found("no such shared journey")),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::moment::now_unix;
    use kante_core::geo::LatLon;
    use kante_core::time::{self, Date};

    fn svc() -> Service {
        svc_of(|_| {})
    }

    fn svc_of(edit: impl FnOnce(&mut Timetable)) -> Service {
        let today: Date = time::from_unix(now_unix()).0;
        let pos = LatLon::from_deg(46.949, 7.439);
        let mut tt = Timetable {
            start_date: today - 1,
            n_days: 3,
            service_words: 1,
            strings: [""].into_iter().collect(),
            stations: vec![Station { gtfs_id: "st".into(), name: "Bern".into(), pos, didok: 0, stops: vec![0], weight: 1, modes: 0 }],
            stops: vec![Stop {
                gtfs_id: "q".into(), sloid: String::new(), station: 0, pos, label: String::new(), sectors: String::new(),
                precision: Precision::Edge, compass: -1, access: QuayAccess::Unknown, modes: 0,
            }],
            stop_pattern_off: vec![0, 0].into(),
            ..Timetable::default()
        };
        edit(&mut tt);
        let dir = std::env::temp_dir().join(format!("kante-grpc-test-{}", std::process::id()));
        Service { app: Arc::new(App::bare(tt)), shares: Shares::open(dir, String::new()) }
    }

    fn refused_for_time<T>(r: Result<Response<T>, Status>) -> bool {
        r.err().is_some_and(|s| s.code() == tonic::Code::InvalidArgument && s.message().contains("time out of range"))
    }
    fn far_times() -> [u32; 3] {
        [now_unix() as u32 + 500 * 86_400, 0, u32::MAX]
    }
    fn coord(lat: f64, lon: f64) -> Option<pb::Coord> {
        Some(wire::coord([lon, lat]))
    }
    fn place(lat: f64, lon: f64) -> Option<pb::PlaceRef> {
        Some(pb::PlaceRef { pos: coord(lat, lon), ..Default::default() })
    }
    fn plan_req(time: Option<u32>, arrive_by: bool, page: Option<String>) -> Request<pb::PlanRequest> {
        let start = Some(pb::plan_request::Start::From(place(46.949, 7.439).unwrap()));
        Request::new(pb::PlanRequest { start, to: place(46.95, 7.44), time, arrive_by, page, ..Default::default() })
    }
    fn walk_req(time: Option<u32>) -> Request<pb::WalkRequest> {
        Request::new(pb::WalkRequest { from: place(46.949, 7.439), to: place(46.95, 7.44), time, ..Default::default() })
    }

    #[tokio::test]
    async fn departures_time_range_top_up_and_slots() {
        use pb::departures_request::At;
        use std::time::Duration;
        let s = svc();
        let dep = |at: At, time: Option<u32>| Request::new(pb::DeparturesRequest { at: Some(at), time, ..Default::default() });
        assert!(s.departures(dep(At::Station("st".into()), None)).await.is_ok());
        assert!(s.departures(dep(At::Station("st".into()), Some(now_unix() as u32))).await.is_ok());
        for t in far_times() {
            assert!(refused_for_time(s.departures(dep(At::Station("st".into()), Some(t))).await));
            assert!(refused_for_time(s.departures(dep(At::Quay("q".into()), Some(t))).await));
        }

        let ask = |at: At, top_up: Option<u32>| Request::new(pb::DeparturesRequest { at: Some(at), top_up, ..Default::default() });
        let tops = |r: Result<Response<pb::DeparturesResponse>, Status>| r.unwrap().into_inner().top_ups;
        let t = tops(s.departures(ask(At::Station("st".into()), Some(6))).await);
        assert_eq!(t.iter().map(|q| (q.quay_id.as_str(), q.departures.len())).collect::<Vec<_>>(), [("q", 0)]);
        assert!(tops(s.departures(ask(At::Station("st".into()), None)).await).is_empty());
        assert!(tops(s.departures(ask(At::Quay("q".into()), Some(6))).await).is_empty());
        assert!(s.get_meta(Request::new(pb::MetaRequest {})).await.unwrap().into_inner().features.iter().any(|f| f == "departures-top-up"));

        let slots = s.app.due_slots.clone();
        let all = slots.clone().acquire_many_owned(slots.available_permits() as u32).await.unwrap();
        let dep0 = || Request::new(pb::DeparturesRequest { at: Some(At::Station("st".into())), ..Default::default() });
        let matched = || Request::new(pb::MatchRequest { from: "st:st".into(), dep: now_unix() as u32, ..Default::default() });
        let wait = Duration::from_millis(100);
        assert!(tokio::time::timeout(wait, s.departures(dep0())).await.is_err());
        assert!(tokio::time::timeout(wait, s.r#match(matched())).await.is_err());
        for at in [Some(At::Station("nope".into())), Some(At::Quay("nope".into())), None] {
            let r = tokio::time::timeout(wait, s.departures(Request::new(pb::DeparturesRequest { at: at.clone(), ..Default::default() }))).await.unwrap();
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
        let s = svc();
        let now = now_unix() as u32;
        let bbox = Some(pb::BBox { south_west: coord(46.94, 7.43), north_east: coord(46.95, 7.44) });
        let trip = |t| Request::new(pb::TripRequest { id: "x".into(), date: "2026-01-01".into(), t: Some(t) });
        let vehicles = |t| Request::new(pb::VehiclesRequest { bbox, t: Some(t) });
        let due = |t| Request::new(pb::DueRequest { at: Some(pb::due_request::At::Station("st:st".into())), t: Some(t), ..Default::default() });
        let identify = |t| Request::new(pb::IdentifyRequest { pos: coord(46.949, 7.439), t: Some(t), ..Default::default() });
        let matched = |dep, arr| Request::new(pb::MatchRequest { from: "st:st".into(), dep, arr, ..Default::default() });
        for t in far_times() {
            assert!(refused_for_time(s.get_trip(trip(t)).await));
            assert!(refused_for_time(s.vehicles(vehicles(t)).await));
            assert!(refused_for_time(s.due(due(t)).await));
            assert!(refused_for_time(s.identify(identify(t)).await));
            assert!(refused_for_time(s.r#match(matched(t, None)).await));
            assert!(refused_for_time(s.r#match(matched(now, Some(t))).await));
            assert!(refused_for_time(s.plan(plan_req(Some(t), false, None)).await));
            assert!(refused_for_time(s.plan(plan_req(Some(t), true, None)).await));
            assert!(refused_for_time(s.plan(plan_req(None, false, Some(format!("l:{t}")))).await));
            assert!(refused_for_time(s.plan(plan_req(None, false, Some(format!("e:{t}")))).await));
            assert!(refused_for_time(s.plan_walk(walk_req(Some(t))).await));
        }
        assert!(s.vehicles(vehicles(now)).await.is_ok() && s.due(due(now)).await.is_ok() && s.identify(identify(now)).await.is_ok());
        assert!(s.r#match(matched(now, Some(now + 3600))).await.is_ok() && !refused_for_time(s.get_trip(trip(now)).await));
        for page in [format!("l:{now}"), format!("e:{now}")] {
            assert!(!refused_for_time(s.plan(plan_req(None, false, Some(page))).await));
        }
        assert!(!refused_for_time(s.plan(plan_req(Some(now), false, None)).await));
        assert!(!refused_for_time(s.plan_walk(walk_req(Some(now))).await));

        let today = time::from_unix(now_unix()).0;
        let at_d = |day: Date, secs: i32| Some(time::to_unix(day, secs) as u32);
        let out = |r: Result<Response<pb::PlanResponse>, Status>| r.err().filter(|s| s.code() == tonic::Code::OutOfRange).map(|s| s.message().to_string());
        let last = time::fmt_date(today + 1);
        for arrive_by in [false, true] {
            let e = out(s.plan(plan_req(at_d(today + 3, 3600), arrive_by, None)).await).unwrap();
            assert!(e.contains(&last) && e.contains(&time::fmt_date(today + 3)));
            assert!(out(s.plan(plan_req(at_d(today - 2, 12 * 3600), arrive_by, None)).await).is_some());
            assert!(out(s.plan(plan_req(at_d(today + 1, 22 * 3600 + 1800), arrive_by, None)).await).is_none());
            assert!(out(s.plan(plan_req(at_d(today - 1, 3600), arrive_by, None)).await).is_none());
            assert!(out(s.plan(plan_req(at_d(today + 2, 1800), arrive_by, None)).await).is_none());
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
        let today: Date = time::from_unix(now_unix()).0;
        let (day, ymd) = (time::fmt_date(today), time::fmt_date(today).replace('-', ""));
        let checked = |trip: &str, date: &str| onboard_of(&s.app, &wire::OnboardRef { trip_id: trip.into(), service_date: date.into(), next_seq: None }).map_err(|e| status_of(e.0, e.1).code());
        assert_eq!((checked("t1", &day).ok(), checked("t1", &ymd).ok()), (Some((0, today)), Some((0, today))));
        assert_eq!(checked("t1", &time::fmt_date(today + 1)).err(), Some(tonic::Code::NotFound));
        assert_eq!(checked("t1", &time::fmt_date(today - 1)).err(), Some(tonic::Code::NotFound));
        assert_eq!(checked("nope", &day).err(), Some(tonic::Code::NotFound));
        for date in [
            "19700101".into(), "20990101".into(), "0000-01-01".into(), "99991231".into(),
            format!("x{ymd}"), format!("{ymd}0"), day.replace('-', "/"), format!("{}-{}", &ymd[..3], &ymd[3..]), ymd[..7].to_string(), String::new(),
        ] {
            assert_eq!(checked("t1", &date).err(), Some(tonic::Code::InvalidArgument), "{date}");
        }
        let plan = |trip: &str, date: &str| {
            let start = Some(pb::plan_request::Start::Onboard(pb::OnboardRef { trip_id: trip.into(), service_date: date.into(), next_seq: Some(1) }));
            Request::new(pb::PlanRequest { start, to: place(46.95, 7.44), ..Default::default() })
        };
        let code = |r: Result<Response<pb::PlanResponse>, Status>| r.err().map(|e| e.code());
        assert_eq!(code(s.plan(plan("t1", "19700101")).await), Some(tonic::Code::InvalidArgument));
        assert_eq!(code(s.plan(plan("t1", &format!("a{ymd}"))).await), Some(tonic::Code::InvalidArgument));
        assert_eq!(code(s.plan(plan("t1", &time::fmt_date(today + 1))).await), Some(tonic::Code::NotFound));
        assert_eq!(code(s.plan(plan("nope", &day)).await), Some(tonic::Code::NotFound));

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
            let onboard = wire::OnboardRef { trip_id: "t1".into(), service_date: time::fmt_date(today), next_seq };
            let req = wire::PlanRequest { from: None, to: wire::PlaceRef { id: Some("st:c".into()), ..Default::default() }, time: Some(at_m), arrive_by: false, onboard: Some(onboard), options: Default::default(), page: None };
            let r = s2.app.plan(&req).unwrap();
            assert!(!r.journeys.is_empty());
            for j in &r.journeys {
                assert_eq!(j.arr, wire::ts(time::to_unix(today, 620 * 60)));
                assert!(j.duration_s >= 0);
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
        let p = wire::PlanRequest::try_from(r).unwrap();
        let d = wire::PlanOptions::default();
        assert_eq!((p.options.walk_speed, p.options.max_walk_min, p.options.transfer_margin_s), (d.walk_speed, d.max_walk_min, 60));
        assert_eq!((p.from.unwrap().heading, p.to.heading), (None, None));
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
        let by_type: HashMap<&str, Decode> = HashMap::from([
            ("MetaRequest", decoded::<pb::MetaRequest> as Decode),
            ("SearchRequest", decoded::<pb::SearchRequest>),
            ("ReverseRequest", decoded::<pb::ReverseRequest>),
            ("PlanRequest", decoded::<pb::PlanRequest>),
            ("WalkRequest", decoded::<pb::WalkRequest>),
            ("ReachRequest", decoded::<pb::ReachRequest>),
            ("DeparturesRequest", decoded::<pb::DeparturesRequest>),
            ("TripRequest", decoded::<pb::TripRequest>),
            ("FormationRequest", decoded::<pb::FormationRequest>),
            ("VehiclesRequest", decoded::<pb::VehiclesRequest>),
            ("StreamVehiclesRequest", decoded::<pb::StreamVehiclesRequest>),
            ("DueRequest", decoded::<pb::DueRequest>),
            ("IdentifyRequest", decoded::<pb::IdentifyRequest>),
            ("MatchRequest", decoded::<pb::MatchRequest>),
            ("SharedJourney", decoded::<pb::SharedJourney>),
            ("GetShareRequest", decoded::<pb::GetShareRequest>),
        ]);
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
            from: Some(end("Bern, Bahnhof", 469_481_075, 74_402_065)),
            to: Some(end("Zürich HB", 473_780_600, 85_402_100)),
            mode: pb::TimeMode::Depart as i32,
            at: now + 3_600,
            rides: "1.TA.91-8-B-j26-1.1.H|2026-12-07|3|5".into(),
            description: "IC 8".into(),
            options: Some(pb::PlanOptions { walk_speed: Some(1.3), max_walk_min: Some(20.0), transfer_margin_s: Some(120), stairs: pb::Stairs::Avoid as i32, modes: vec![pb::Mode::Rail as i32], ..Default::default() }),
            core: None,
        };
        assert!(shares::Shared::try_from(shared.clone()).is_ok());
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
}
