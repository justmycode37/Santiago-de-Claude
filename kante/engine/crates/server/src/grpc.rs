//! The API (kante/proto/kante/v1/engine.proto) over gRPC and gRPC-Web: each call is answered by `api.rs`, its answer
//! turned into the API's message (`wire.rs`).

use crate::api::{self, ApiError};
use crate::moment::Moment;
use crate::pb::{self, engine_server::Engine};
use crate::shares::{self, Shares};
use crate::state::App;
use crate::{formation, liveapi, wire};
use kante_core::time;
use axum::http::StatusCode;
use std::pin::Pin;
use std::sync::Arc;
use tonic::{Request, Response, Status};

/// Request messages larger than this are refused (the largest, a shared journey, is a few kB).
const MAX_REQUEST: usize = 64 * 1024;

pub struct Service {
    app: Arc<App>,
    shares: Arc<Shares>,
}

/// The gRPC service, for `tonic::service::Routes`.
pub fn service(app: Arc<App>, shares: Arc<Shares>) -> pb::engine_server::EngineServer<Service> {
    pb::engine_server::EngineServer::new(Service { app, shares }).max_decoding_message_size(MAX_REQUEST)
}

/// An HTTP status as the gRPC status that means the same to a client: the request is refused (it is up), or it failed.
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

impl Service {
    /// A short lookup (Search, Reverse, GetTrip) off the request threads, on slots of its own: many at once neither
    /// hold up the other calls nor wait behind plans.
    async fn lookup<T: Send + 'static>(&self, work: impl FnOnce(&App) -> Result<T, ApiError> + Send + 'static) -> Result<T, Status> {
        let app = self.app.clone();
        let res = liveapi::run_heavy(&self.app.lookup_slots, liveapi::LOOKUP_SLOT_WAIT, move || work(&app)).await;
        res.map_err(ApiError::from).and_then(|r| r).map_err(refused)
    }
}

/// A time a request carries, checked as every request's is (moment.rs).
fn at(t: u32) -> Result<Moment, Status> {
    Moment::try_from(i64::from(t)).map_err(|e| Status::invalid_argument(e.to_string()))
}

/// A journey asked for on a day the timetable has (by its Swiss date, so 23:30 on its last day is one, and so is the
/// night after it, until NIGHT_AFTER_S, which its last day's trips still run into): else OUT_OF_RANGE, naming the days
/// it has, for the app to say so rather than "no connection". (The whole day after the last was let in: a journey asked
/// for at noon of it found nothing, and the app said "no connection".)
fn in_timetable(tt: &kante_core::Timetable, t: Moment) -> Result<(), Status> {
    let (day, secs) = t.service_time();
    if day < tt.start_date || day > tt.end_date() + 1 || (day == tt.end_date() + 1 && secs >= NIGHT_AFTER_S) {
        let (from, to, day) = (time::fmt_date(tt.start_date), time::fmt_date(tt.end_date()), time::fmt_date(day));
        return Err(Status::out_of_range(format!("no timetable for {day}: it runs from {from} to {to}")));
    }
    Ok(())
}

/// How far into the day after the timetable's last day its trips are still asked for: the night's buses and trains of
/// the last day run until about four in the morning.
const NIGHT_AFTER_S: i32 = 6 * 3600;

fn at_opt(t: Option<u32>) -> Result<Option<Moment>, Status> {
    t.map(at).transpose()
}

fn ok<T>(v: impl Into<T>) -> Result<Response<T>, Status> {
    Ok(Response::new(v.into()))
}

fn count(n: Option<u32>) -> Option<usize> {
    n.map(|n| n as usize)
}

// ------------------------------------------------------------------ decoding requests

/// The requests' numbers that are no numbers (NaN, ±∞: a float field may carry them, JSON could not) as if not sent,
/// for every request in one place: grpc.rs's codec (build.rs) calls this on each as it is decoded, and a new request
/// type does not build until it says which of its fields are floats.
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
        for v in &mut self.via {
            v.place.finite();
        }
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

/// prost's codec, but each request is made `Finite` as it is decoded.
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
        ok(api::meta_of(&self.app))
    }

    async fn search(&self, r: Request<pb::SearchRequest>) -> Result<Response<pb::SearchResponse>, Status> {
        let r = r.into_inner();
        let within = r.within.map(|b| api::bbox_of(&wire::bbox(Some(b)))).transpose().map_err(refused)?;
        let p = api::SearchParams {
            q: r.q,
            lat: r.near.map(pb::Coord::lat),
            lon: r.near.map(pb::Coord::lon),
            limit: count(r.limit),
            tags: r.tags,
            within,
            radius_m: r.radius_m,
            named: r.named,
        };
        let res = self.lookup(move |app| api::search_of(app, p)).await?;
        ok(pb::SearchResponse { results: res.results.into_iter().map(Into::into).collect() })
    }

    async fn reverse(&self, r: Request<pb::ReverseRequest>) -> Result<Response<pb::Place>, Status> {
        let pos = r.into_inner().pos.ok_or_else(|| Status::invalid_argument("pos is required"))?;
        self.lookup(move |app| api::reverse_of(app, pos.lat(), pos.lon())).await.map(|p| Response::new(p.into()))
    }

    async fn plan(&self, r: Request<pb::PlanRequest>) -> Result<Response<pb::PlanResponse>, Status> {
        let req: crate::model::PlanRequest = r.into_inner().try_into().map_err(Status::invalid_argument)?;
        // (a further page goes on from a list already given: past the timetable's end it is only empty; one already on
        // board is on a trip the timetable has)
        if req.page.is_none() && req.onboard.is_none() {
            in_timetable(&self.app.tt, req.time.unwrap_or_else(Moment::now))?;
        }
        api::plan_of(self.app.clone(), req).await.map(|p| Response::new(p.into())).map_err(refused)
    }

    async fn plan_walk(&self, r: Request<pb::WalkRequest>) -> Result<Response<pb::Walk>, Status> {
        api::walk_of(self.app.clone(), r.into_inner().try_into().map_err(Status::invalid_argument)?).await.map(|w| Response::new(w.into())).map_err(refused)
    }

    async fn reach(&self, r: Request<pb::ReachRequest>) -> Result<Response<pb::ReachResponse>, Status> {
        let stops = api::reach_of(self.app.clone(), r.into_inner().into()).await.map_err(refused)?;
        let stops = stops.into_iter().map(|(quay_id, secs, via)| pb::ReachStop { quay_id, secs, via: wire::reach_via(via) }).collect();
        ok(pb::ReachResponse { stops })
    }

    async fn departures(&self, r: Request<pb::DeparturesRequest>) -> Result<Response<pb::DeparturesResponse>, Status> {
        use pb::departures_request::At;
        let r = r.into_inner();
        let (station, quay) = match r.at {
            Some(At::Station(s)) => (Some(s), None),
            Some(At::Quay(q)) => (None, Some(q)),
            None => (None, None),
        };
        let p = api::DepParams { station, quay, time: at_opt(r.time)?, limit: count(r.limit), top_up: count(r.top_up) };
        api::departures_of(self.app.clone(), p).await.map(|d| Response::new(d.into())).map_err(refused)
    }

    async fn get_trip(&self, r: Request<pb::TripRequest>) -> Result<Response<pb::Trip>, Status> {
        let r = r.into_inner();
        let t = at_opt(r.t)?;
        self.lookup(move |app| api::trip_of(app, r.id, &r.date, t)).await.map(|t| Response::new(t.into()))
    }

    async fn get_formation(&self, r: Request<pb::FormationRequest>) -> Result<Response<pb::Formation>, Status> {
        let r = r.into_inner();
        match formation::fetch(self.app.clone(), &r.evu, &r.date, &r.train).await {
            Ok(k) if k.status == StatusCode::OK => k.formation.as_deref().cloned().map(Response::new).ok_or_else(|| Status::unavailable("the Train Formation Service's answer is not JSON")),
            Ok(_) => Err(Status::not_found("no formation for this train")),
            // no key on this server, or one the service refused: a part this engine has not got
            Err((StatusCode::SERVICE_UNAVAILABLE, msg)) => Err(Status::failed_precondition(msg)),
            Err((status, msg)) => Err(status_of(status, msg)),
        }
    }

    async fn vehicles(&self, r: Request<pb::VehiclesRequest>) -> Result<Response<pb::VehiclesResponse>, Status> {
        let r = r.into_inner();
        let bbox = api::bbox_of(&wire::bbox(r.bbox)).map_err(refused)?;
        api::vehicles_of(self.app.clone(), bbox, at_opt(r.t)?).await.map(|v| Response::new(v.into())).map_err(refused)
    }

    type StreamVehiclesStream = VehicleStream;

    async fn stream_vehicles(&self, r: Request<pb::StreamVehiclesRequest>) -> Result<Response<VehicleStream>, Status> {
        use futures_util::StreamExt;
        let bbox = api::bbox_of(&wire::bbox(r.into_inner().bbox)).and_then(api::vehicle_box).map_err(refused)?;
        let slot = liveapi::StreamSlot::take(&self.app).ok_or_else(|| Status::resource_exhausted("too many open streams; ask Vehicles"))?;
        let stream: VehicleStream = Box::pin(liveapi::stream(self.app.clone(), bbox, slot).map(|v| Ok(v.into())));
        let mut res = Response::new(stream);
        // sent as it comes: not held back by a proxy, nor compressed (main.rs)
        res.metadata_mut().insert("x-accel-buffering", tonic::metadata::MetadataValue::from_static("no"));
        Ok(res)
    }

    async fn due(&self, r: Request<pb::DueRequest>) -> Result<Response<pb::DueResponse>, Status> {
        use pb::due_request::At;
        let r = r.into_inner();
        let mut p = api::DueParams { radius: r.radius, t: at_opt(r.t)?, before: r.before.map(i64::from), after: r.after.map(i64::from), limit: count(r.limit), to: r.to, ..Default::default() };
        match r.at {
            Some(At::Quay(q)) => p.quay = Some(q),
            Some(At::Station(s)) => p.station = Some(s),
            Some(At::Near(c)) => (p.lat, p.lon) = (Some(c.lat()), Some(c.lon())),
            None => {}
        }
        api::due_of(self.app.clone(), p).await.map(|d| Response::new(d.into())).map_err(refused)
    }

    async fn identify(&self, r: Request<pb::IdentifyRequest>) -> Result<Response<pb::IdentifyResponse>, Status> {
        let r = r.into_inner();
        let pos = r.pos.ok_or_else(|| Status::invalid_argument("pos is required"))?;
        let p = api::IdentifyParams { lat: pos.lat(), lon: pos.lon(), t: at_opt(r.t)?, line: r.line, headsign: r.headsign, bearing: r.bearing, radius: r.radius, quay: r.quay };
        api::identify_of(self.app.clone(), p).await.map(|i| Response::new(i.into())).map_err(refused)
    }

    async fn r#match(&self, r: Request<pb::MatchRequest>) -> Result<Response<pb::MatchResponse>, Status> {
        let r = r.into_inner();
        let p = api::MatchParams { from: r.from, dep: at(r.dep)?, to: r.to, arr: at_opt(r.arr)?, line: r.line, number: r.number };
        api::match_of(self.app.clone(), p).await.map(|m| Response::new(m.into())).map_err(refused)
    }

    async fn save_share(&self, r: Request<pb::SharedJourney>) -> Result<Response<pb::SaveShareResponse>, Status> {
        let client = shares::client(&r.metadata().clone().into_headers());
        let s = r.into_inner().try_into().map_err(Status::invalid_argument)?;
        let (id, _) = shares::keep(&self.shares, s, &client).await.map_err(|(status, msg)| status_of(status, msg))?;
        ok(pb::SaveShareResponse { id, app: shares::app_of(&self.shares).to_string() })
    }

    async fn get_share(&self, r: Request<pb::GetShareRequest>) -> Result<Response<pb::SharedJourney>, Status> {
        match shares::fetch(&self.shares, r.into_inner().id).await {
            Some(s) => ok(s),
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
    use kante_core::*;

    /// An engine whose timetable has one station (`st`, with the quay `q`) and nothing calling there.
    fn svc() -> Service {
        svc_of(|_| {})
    }

    /// [`svc`], with its timetable changed by `edit`.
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
            stop_pattern_off: vec![0, 0].into(),
            ..Timetable::default()
        };
        edit(&mut tt);
        let dir = std::env::temp_dir().join(format!("kante-grpc-test-{}", std::process::id()));
        let mut app = App::bare(tt);
        // (no footpaths, but of these stops: a change is looked for other ways in them)
        for fp in [&mut app.fp_normal, &mut app.fp_step_free, &mut app.fp_few] {
            fp.off = vec![0; app.tt.stops.len() + 1].into();
        }
        Service { app: Arc::new(app), shares: Shares::open(dir, String::new()) }
    }

    /// Refused as a client's mistake, because of the time.
    fn refused_for_time<T>(r: Result<Response<T>, Status>) -> bool {
        r.err().is_some_and(|s| s.code() == tonic::Code::InvalidArgument && s.message().contains("time out of range"))
    }

    /// A time no request may ask about: far past the timetable, far before it, and the ends of the API's times.
    fn far_times() -> [u32; 3] {
        [now_unix() as u32 + 500 * 86_400, 0, u32::MAX]
    }

    fn coord(lat: f64, lon: f64) -> Option<pb::Coord> {
        Some(crate::wire::coord([lon, lat]))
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
    async fn departures_at_a_time_out_of_range_are_refused() {
        use pb::departures_request::At;
        let s = svc();
        let dep = |at: At, time: Option<u32>| Request::new(pb::DeparturesRequest { at: Some(at), time, ..Default::default() });
        assert!(s.departures(dep(At::Station("st".into()), None)).await.is_ok());
        assert!(s.departures(dep(At::Station("st".into()), Some(now_unix() as u32))).await.is_ok());
        for t in far_times() {
            assert!(refused_for_time(s.departures(dep(At::Station("st".into()), Some(t))).await), "{t}");
            assert!(refused_for_time(s.departures(dep(At::Quay("q".into()), Some(t))).await), "{t}");
        }
    }

    #[tokio::test]
    async fn a_station_s_board_tops_up_its_sparse_quays_when_asked() {
        use pb::departures_request::At;
        let s = svc();
        let ask = |at: At, top_up: Option<u32>| Request::new(pb::DeparturesRequest { at: Some(at), top_up, ..Default::default() });
        let tops = |r: Result<Response<pb::DeparturesResponse>, Status>| r.unwrap().into_inner().top_ups;
        // its one quay has no departure: its own (none) come with the board, under its id
        let t = tops(s.departures(ask(At::Station("st".into()), Some(6))).await);
        assert_eq!(t.iter().map(|q| (q.quay_id.as_str(), q.departures.len())).collect::<Vec<_>>(), [("q", 0)]);
        // not asked, or asked of a quay: none
        assert!(tops(s.departures(ask(At::Station("st".into()), None)).await).is_empty());
        assert!(tops(s.departures(ask(At::Quay("q".into()), Some(6))).await).is_empty());
        // and the meta says the engine has it
        assert!(s.get_meta(Request::new(pb::MetaRequest {})).await.unwrap().into_inner().features.iter().any(|f| f == "departures-top-up"));
    }

    /// Departures and matches scan departures, which can build a day's index: they wait for a board slot, off the
    /// request threads, as due boards do, and are answered once one is free.
    #[tokio::test]
    async fn boards_and_matches_wait_for_a_free_slot() {
        use pb::departures_request::At;
        use std::time::Duration;
        let s = svc();
        let slots = s.app.due_slots.clone();
        let all = slots.clone().acquire_many_owned(slots.available_permits() as u32).await.unwrap();
        let dep = || Request::new(pb::DeparturesRequest { at: Some(At::Station("st".into())), ..Default::default() });
        let matched = || Request::new(pb::MatchRequest { from: "st:st".into(), dep: now_unix() as u32, ..Default::default() });
        let wait = Duration::from_millis(100);
        assert!(tokio::time::timeout(wait, s.departures(dep())).await.is_err(), "answered without a slot");
        assert!(tokio::time::timeout(wait, s.r#match(matched())).await.is_err(), "answered without a slot");
        // a request that names no known place is refused at once, without waiting for a slot
        let bad = |at: Option<At>| Request::new(pb::DeparturesRequest { at, ..Default::default() });
        for at in [Some(At::Station("nope".into())), Some(At::Quay("nope".into())), None] {
            let r = tokio::time::timeout(wait, s.departures(bad(at.clone()))).await.expect("waited for a slot");
            assert_eq!(r.err().map(|e| e.code()), Some(tonic::Code::InvalidArgument), "{at:?}");
        }
        let r = tokio::time::timeout(wait, s.r#match(Request::new(pb::MatchRequest { from: "nope".into(), dep: now_unix() as u32, ..Default::default() }))).await;
        assert_eq!(r.expect("waited for a slot").err().map(|e| e.code()), Some(tonic::Code::InvalidArgument));
        drop(all);
        assert!(s.departures(dep()).await.is_ok());
        assert!(s.r#match(matched()).await.is_ok());
        // shutting down (the slots closed): the request failed, as every heavy call says
        slots.close();
        assert_eq!(s.departures(dep()).await.err().map(|e| e.code()), Some(tonic::Code::Internal));
        assert_eq!(s.r#match(matched()).await.err().map(|e| e.code()), Some(tonic::Code::Internal));
    }

    /// Every call that waits for a slot, with none free: RESOURCE_EXHAUSTED ("busy: try again", the engine is up),
    /// neither INTERNAL nor UNAVAILABLE, which the app takes for an engine that is down (src/engine.ts).
    #[tokio::test(start_paused = true)]
    async fn a_call_no_slot_comes_free_for_is_answered_busy() {
        use pb::departures_request::At;
        let s = svc();
        let app = s.app.clone();
        let mut held = Vec::new();
        for slots in [&app.plan_slots, &app.due_slots, &app.heavy, &app.lookup_slots] {
            held.push(slots.clone().acquire_many_owned(slots.available_permits() as u32).await.unwrap());
        }
        let bbox = Some(pb::BBox { south_west: coord(46.94, 7.43), north_east: coord(46.95, 7.44) });
        let busy = |what: &str, code: Option<tonic::Code>| assert_eq!(code, Some(tonic::Code::ResourceExhausted), "{what}");
        busy("Plan", s.plan(plan_req(None, false, None)).await.err().map(|e| e.code()));
        busy("PlanWalk", s.plan_walk(walk_req(None)).await.err().map(|e| e.code()));
        busy("Reach", s.reach(Request::new(pb::ReachRequest { from: place(46.949, 7.439), ..Default::default() })).await.err().map(|e| e.code()));
        busy("Departures", s.departures(Request::new(pb::DeparturesRequest { at: Some(At::Station("st".into())), ..Default::default() })).await.err().map(|e| e.code()));
        busy("Due", s.due(Request::new(pb::DueRequest { at: Some(pb::due_request::At::Station("st:st".into())), ..Default::default() })).await.err().map(|e| e.code()));
        busy("Match", s.r#match(Request::new(pb::MatchRequest { from: "st:st".into(), dep: now_unix() as u32, ..Default::default() })).await.err().map(|e| e.code()));
        busy("Vehicles", s.vehicles(Request::new(pb::VehiclesRequest { bbox, t: None })).await.err().map(|e| e.code()));
        busy("Identify", s.identify(Request::new(pb::IdentifyRequest { pos: coord(46.949, 7.439), ..Default::default() })).await.err().map(|e| e.code()));
        busy("Search", s.search(Request::new(pb::SearchRequest { q: "Bern".into(), ..Default::default() })).await.err().map(|e| e.code()));
        busy("Reverse", s.reverse(Request::new(pb::ReverseRequest { pos: coord(46.949, 7.439) })).await.err().map(|e| e.code()));
        busy("GetTrip", s.get_trip(Request::new(pb::TripRequest { id: "x".into(), date: "2026-01-01".into(), t: None })).await.err().map(|e| e.code()));
        // a stream stays open: its first list is waited for, and comes as soon as a slot is free
        use futures_util::StreamExt;
        let slot = liveapi::StreamSlot::take(&app).unwrap();
        let mut stream = Box::pin(liveapi::stream(app.clone(), kante_core::geo::BBox::from_deg(46.94, 7.43, 46.95, 7.44), slot));
        assert!(tokio::time::timeout(liveapi::SLOT_WAIT * 3, stream.next()).await.is_err(), "no list, and not ended");
        held.clear();
        let soon = std::time::Duration::from_secs(1);
        assert!(tokio::time::timeout(soon, stream.next()).await.is_ok_and(|v| v.is_some()), "the first list, at once");
        // a later list no slot comes free for is left out, and the next one is sent
        let all = app.heavy.clone().acquire_many_owned(app.heavy.available_permits() as u32).await.unwrap();
        assert!(tokio::time::timeout(std::time::Duration::from_secs(40), stream.next()).await.is_err(), "no list, and not ended");
        drop(all);
        assert!(stream.next().await.is_some(), "the next list is sent");
    }

    /// Search runs off the request threads, and reads 200 characters of the query at most, cut at a character.
    #[tokio::test]
    async fn a_search_reads_at_most_200_characters() {
        let name = format!("a{}", "ü".repeat(199));
        let s = svc_of(|tt| tt.stations[0].name = name.clone());
        let found = |q: String| async { s.search(Request::new(pb::SearchRequest { q, ..Default::default() })).await.unwrap().into_inner().results.len() };
        assert_eq!(found(name.clone()).await, 1);
        // (uncut, the 250 would match no word of the name; a cut at byte 200 falls inside an umlaut, and panics)
        assert!(!name.is_char_boundary(200));
        assert_eq!(found(format!("{name}{}", "ü".repeat(50))).await, 1, "the first 200 characters are searched");
        assert_eq!(found(format!("a{}x", "ü".repeat(198))).await, 0, "all 200 are");
    }

    #[tokio::test]
    async fn no_call_takes_a_time_out_of_range() {
        let s = svc();
        let now = now_unix() as u32;
        let bbox = Some(pb::BBox { south_west: coord(46.94, 7.43), north_east: coord(46.95, 7.44) });
        let trip = |t| Request::new(pb::TripRequest { id: "x".into(), date: "2026-01-01".into(), t: Some(t) });
        let vehicles = |t| Request::new(pb::VehiclesRequest { bbox, t: Some(t) });
        let due = |t| Request::new(pb::DueRequest { at: Some(pb::due_request::At::Station("st:st".into())), t: Some(t), ..Default::default() });
        let identify = |t| Request::new(pb::IdentifyRequest { pos: coord(46.949, 7.439), t: Some(t), ..Default::default() });
        let matched = |dep, arr| Request::new(pb::MatchRequest { from: "st:st".into(), dep, arr, ..Default::default() });
        for t in far_times() {
            assert!(refused_for_time(s.get_trip(trip(t)).await), "{t}");
            assert!(refused_for_time(s.vehicles(vehicles(t)).await), "{t}");
            assert!(refused_for_time(s.due(due(t)).await), "{t}");
            assert!(refused_for_time(s.identify(identify(t)).await), "{t}");
            assert!(refused_for_time(s.r#match(matched(t, None)).await), "{t}");
            assert!(refused_for_time(s.r#match(matched(now, Some(t))).await), "{t}");
            assert!(refused_for_time(s.plan(plan_req(Some(t), false, None)).await), "{t}");
            assert!(refused_for_time(s.plan(plan_req(Some(t), true, None)).await), "{t}");
            assert!(refused_for_time(s.plan(plan_req(None, false, Some(format!("l:{t}")))).await), "{t}");
            assert!(refused_for_time(s.plan(plan_req(None, false, Some(format!("e:{t}")))).await), "{t}");
            assert!(refused_for_time(s.plan_walk(walk_req(Some(t))).await), "{t}");
        }
        // the same requests at a time within range are answered (or refused for something else)
        assert!(s.vehicles(vehicles(now)).await.is_ok());
        assert!(s.due(due(now)).await.is_ok());
        assert!(s.identify(identify(now)).await.is_ok());
        assert!(s.r#match(matched(now, Some(now + 3600))).await.is_ok());
        assert!(!refused_for_time(s.get_trip(trip(now)).await));
        for page in [format!("l:{now}"), format!("e:{now}")] {
            assert!(!refused_for_time(s.plan(plan_req(None, false, Some(page))).await));
        }
        assert!(!refused_for_time(s.plan(plan_req(Some(now), false, None)).await));
        assert!(!refused_for_time(s.plan_walk(walk_req(Some(now))).await));
    }

    #[tokio::test]
    async fn an_onboard_plan_needs_a_date_in_range_on_which_its_trip_runs() {
        // the trip `t1`, running today only (its pattern is never looked at: no plan gets that far)
        let s = svc_of(|tt| {
            tt.strings.push("t1");
            tt.trips = vec![Trip { pattern: 0, service: 0, headsign: 0, short_name: 0, gtfs_id: 1, sjyid: 0, flags: 0, headway_s: 0, pad: 0 }].into();
            tt.service_bits = vec![0b010].into();
        });
        let today: Date = time::from_unix(now_unix()).0;
        let (day, ymd) = (time::fmt_date(today), time::fmt_date(today).replace('-', ""));
        let onboard = |trip: &str, date: &str| crate::model::OnboardRef { trip_id: trip.into(), service_date: date.into(), next_seq: None };
        let checked = |trip: &str, date: &str| api::onboard_of(&s.app, &onboard(trip, date)).map_err(|e| status_of(e.0, e.1).code());
        assert_eq!(checked("t1", &day).ok(), Some((0, today)));
        assert_eq!(checked("t1", &ymd).ok(), Some((0, today)));
        // a day it does not run, and a trip there is not: not there
        assert_eq!(checked("t1", &time::fmt_date(today + 1)).err(), Some(tonic::Code::NotFound));
        assert_eq!(checked("t1", &time::fmt_date(today - 1)).err(), Some(tonic::Code::NotFound));
        assert_eq!(checked("nope", &day).err(), Some(tonic::Code::NotFound));
        // a date far from now, or one that is no date: the client's mistake
        let junk = [format!("x{ymd}"), format!("{ymd}0"), day.replace('-', "/"), format!("{}-{}", &ymd[..3], &ymd[3..]), ymd[..7].to_string(), String::new()];
        for date in ["19700101", "20990101", "0000-01-01", "99991231"].map(String::from).iter().chain(&junk) {
            assert_eq!(checked("t1", date).err(), Some(tonic::Code::InvalidArgument), "{date}");
        }
        // and so the plan is refused, before any search
        let plan = |trip: &str, date: &str| {
            let start = Some(pb::plan_request::Start::Onboard(pb::OnboardRef { trip_id: trip.into(), service_date: date.into(), next_seq: Some(1) }));
            Request::new(pb::PlanRequest { start, to: place(46.95, 7.44), ..Default::default() })
        };
        let code = |r: Result<Response<pb::PlanResponse>, Status>| r.err().map(|e| e.code());
        assert_eq!(code(s.plan(plan("t1", "19700101")).await), Some(tonic::Code::InvalidArgument));
        assert_eq!(code(s.plan(plan("t1", &format!("a{ymd}"))).await), Some(tonic::Code::InvalidArgument));
        assert_eq!(code(s.plan(plan("t1", &time::fmt_date(today + 1))).await), Some(tonic::Code::NotFound));
        assert_eq!(code(s.plan(plan("nope", &day)).await), Some(tonic::Code::NotFound));
    }

    #[tokio::test]
    async fn an_onboard_plan_never_rides_from_the_first_stop_which_has_no_arrival() {
        // the trip `t1`, today at 10:00 from `q` (Bern), 10:10 at `b` and 10:20 at `c`
        let s = svc_of(|tt| {
            for (id, lat) in [("b", 46.96), ("c", 46.97)] {
                let (pos, n) = (LatLon::from_deg(lat, 7.439), tt.stops.len() as u32);
                tt.stations.push(Station { gtfs_id: id.into(), name: id.into(), pos, didok: 0, stops: vec![n], weight: 1, modes: 0 });
                tt.stops.push(Stop { gtfs_id: id.into(), station: n, pos, ..tt.stops[0].clone() });
            }
            tt.strings.push("t1");
            tt.agencies = vec![Agency { gtfs_id: "a".into(), name: "A".into() }];
            tt.lines = vec![Line { gtfs_route_id: "1".into(), name: "1".into(), category: String::new(), mode: Mode::Bus, route_type: 0, agency: 0 }];
            tt.patterns = vec![Pattern { line: 0, stops_off: 0, n_stops: 3, trips_off: 0, n_trips: 1 }].into();
            (tt.pattern_stops, tt.pattern_flags) = (vec![0, 1, 2].into(), vec![0; 3].into());
            tt.trips = vec![Trip { pattern: 0, service: 0, headsign: 0, short_name: 0, gtfs_id: 1, sjyid: 0, flags: 0, headway_s: 0, pad: 0 }].into();
            tt.set_times(&[600, 610, 620].iter().flat_map(|m| [m * 60, m * 60]).collect::<Vec<i32>>());
            tt.service_bits = vec![0b010].into();
            (tt.stop_pattern_off, tt.stop_patterns) = (vec![0, 1, 2, 3].into(), vec![(0, 0), (0, 1), (0, 2)].into());
        });
        let today: Date = time::from_unix(now_unix()).0;
        let at = Moment::try_from(time::to_unix(today, 9 * 3600)).unwrap();
        // the stop asked for next is `q`, `b`, or none: each a ride on to `c`, there at 10:20
        for next_seq in [Some(0), Some(1), None] {
            let onboard = crate::model::OnboardRef { trip_id: "t1".into(), service_date: time::fmt_date(today), next_seq };
            let to = crate::model::PlaceRef { id: Some("st:c".into()), ..Default::default() };
            let req = crate::model::PlanRequest { from: None, to, time: Some(at), arrive_by: false, onboard: Some(onboard), options: Default::default(), page: None, via: Vec::new() };
            let r = s.app.plan(&req).unwrap();
            assert!(!r.journeys.is_empty(), "{next_seq:?}");
            for j in &r.journeys {
                assert_eq!(j.arr, time::to_unix(today, 620 * 60), "{next_seq:?}");
                assert!(j.duration_s >= 0, "{next_seq:?}");
                for l in &j.legs {
                    if let crate::model::Leg::Ride(r) = l {
                        assert!(r.from.seq >= 1 && r.from.arr.is_some() && r.to.arr.is_some(), "{next_seq:?}");
                    }
                }
            }
        }
    }

    #[tokio::test]
    async fn a_journey_on_a_day_without_timetable_is_out_of_range() {
        let s = svc();
        // (the timetable runs from yesterday to tomorrow)
        let today = time::from_unix(now_unix()).0;
        let at = |day: Date, secs: i32| Some(time::to_unix(day, secs) as u32);
        let out = |r: Result<Response<pb::PlanResponse>, Status>| r.err().filter(|s| s.code() == tonic::Code::OutOfRange).map(|s| s.message().to_string());
        let last = time::fmt_date(today + 1);
        for arrive_by in [false, true] {
            let e = out(s.plan(plan_req(at(today + 3, 3600), arrive_by, None)).await).expect("after its last day");
            assert!(e.contains(&last) && e.contains(&time::fmt_date(today + 3)), "{e}");
            assert!(out(s.plan(plan_req(at(today - 2, 12 * 3600), arrive_by, None)).await).is_some(), "before its first day");
            // late on its last day, and early on its first, it has
            assert!(out(s.plan(plan_req(at(today + 1, 22 * 3600 + 1800), arrive_by, None)).await).is_none());
            assert!(out(s.plan(plan_req(at(today - 1, 3600), arrive_by, None)).await).is_none());
            // and the night after its last day, which its last day's trips run into, but not the day after it
            assert!(out(s.plan(plan_req(at(today + 2, 1800), arrive_by, None)).await).is_none());
            let e = out(s.plan(plan_req(at(today + 2, 12 * 3600), arrive_by, None)).await).expect("the day after its last day");
            assert!(e.contains(&last), "{e}");
        }
        // a further page is not refused for its day
        let page = format!("l:{}", time::to_unix(today + 5, 3600));
        assert!(out(s.plan(plan_req(None, false, Some(page))).await).is_none());
    }

    #[test]
    fn numbers_that_are_no_numbers_are_as_if_not_sent() {
        let options = pb::PlanOptions { walk_speed: Some(f32::INFINITY), max_walk_min: Some(f32::NAN), transfer_margin_s: Some(60), ..Default::default() };
        let place = pb::PlaceRef { id: Some("st:1".into()), heading: Some(f32::NAN), ..Default::default() };
        let mut r = pb::PlanRequest { start: Some(pb::plan_request::Start::From(place.clone())), to: Some(place), options: Some(options), ..Default::default() };
        r.finite(); // as the codec does to each request it decodes
        let p = crate::model::PlanRequest::try_from(r).unwrap();
        let d = crate::model::PlanOptions::default();
        assert_eq!((p.options.walk_speed, p.options.max_walk_min, p.options.transfer_margin_s), (d.walk_speed, d.max_walk_min, 60));
        assert_eq!((p.from.unwrap().heading, p.to.heading), (None, None));
        let mut due = pb::DueRequest { radius: Some(f32::NEG_INFINITY), ..Default::default() };
        due.finite();
        assert_eq!(due.radius, None);
    }

    /// Every float a request can carry (however deep: in a nested message, a oneof or a list) is made finite by the
    /// request's `Finite`, found from the schema itself: a float field added later to a request, or to a message in
    /// one, fails here until `Finite` covers it (the compiler only checks that each request type has a `Finite`).
    #[test]
    fn every_float_a_request_can_carry_is_made_finite() {
        use prost::Message;
        use prost_types::field_descriptor_proto::Type;
        use prost_types::DescriptorProto;
        use std::collections::HashMap;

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

        // the fields that lead from a message to each float in it (a message already on the way is not entered again)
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
        // a request with only that float, NaN, as protobuf bytes; and what a NaN looks like in them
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
        // a request as the codec decodes it (made finite), encoded again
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
                let names: Vec<_> = path.iter().map(|p| p.2.as_str()).collect();
                let again = decode(&bytes);
                assert!(!again.windows(nan.len()).any(|w| w == nan), "{short}.{}: a NaN is kept; make it finite in its Finite", names.join("."));
                checked += 1;
            }
        }
        // PlanOptions (2) in four requests, PlaceRef.heading in five places, a walk's limit, Due's and Identify's
        assert!(checked >= 17, "only {checked} floats found in the requests");
    }

    fn shared(now: u32) -> pb::SharedJourney {
        let end = |title: &str, lat_e7, lon_e7| pb::ShareEnd { title: title.into(), subtitle: None, pos: Some(pb::Coord { lat_e7, lon_e7 }), kante_id: None };
        pb::SharedJourney {
            from: Some(end("Bern, Bahnhof", 469_481_075, 74_402_065)),
            to: Some(end("Zürich HB", 473_780_600, 85_402_100)),
            mode: pb::TimeMode::Depart as i32,
            at: now + 3_600,
            rides: "1.TA.91-8-B-j26-1.1.H|2026-12-07|3|5".into(),
            description: "IC 8".into(),
            options: Some(pb::PlanOptions { walk_speed: Some(1.3), max_walk_min: Some(20.0), transfer_margin_s: Some(120), stairs: pb::Stairs::Avoid as i32, modes: vec![pb::Mode::Rail as i32], ..Default::default() }),
            core: None,
            via: None,
            via_stay_s: 0,
        }
    }

    #[test]
    fn a_shared_journey_keeps_its_via() {
        let now = crate::moment::now_unix() as u32;
        let olten = pb::ShareEnd { title: "Olten".into(), subtitle: None, pos: Some(pb::Coord { lat_e7: 473_518_000, lon_e7: 79_078_000 }), kante_id: Some("st:8500218".into()) };
        let sent = pb::SharedJourney { via: Some(olten.clone()), via_stay_s: 900, ..shared(now) };
        let kept = shares::Shared::try_from(sent.clone()).unwrap();
        assert_eq!((kept.via.as_ref().map(|v| v.title.as_str()), kept.via_stay_s), (Some("Olten"), Some(900)));
        assert_eq!(pb::SharedJourney::from(kept), sent);
        // without a stay, and without a via
        assert_eq!(shares::Shared::try_from(pb::SharedJourney { via: Some(olten.clone()), ..shared(now) }).unwrap().via_stay_s, None);
        assert_eq!(pb::SharedJourney::from(shares::Shared::try_from(shared(now)).unwrap()), shared(now));
        // a via without its position is no via
        assert!(shares::Shared::try_from(pb::SharedJourney { via: Some(pb::ShareEnd { pos: None, ..olten }), ..shared(now) }).is_err());
    }

    #[tokio::test]
    async fn a_plan_through_stations_is_checked() {
        let s = svc();
        assert!(s.get_meta(Request::new(pb::MetaRequest {})).await.unwrap().into_inner().features.iter().any(|f| f == "via"));
        let via = |station: &str, stay_s: u32| pb::Via { station: station.into(), stay_s, place: None };
        let plan = |to: Option<pb::PlaceRef>, via: Vec<pb::Via>| {
            let start = Some(pb::plan_request::Start::From(place(46.949, 7.439).unwrap()));
            Request::new(pb::PlanRequest { start, to, via, ..Default::default() })
        };
        let code = |r: Result<Response<pb::PlanResponse>, Status>| r.err().map(|e| e.code());
        let to_st = Some(pb::PlaceRef { id: Some("st:st".into()), ..Default::default() });
        for (to, v) in [
            (place(46.95, 7.44), vec![via("st:st", 0); 4]),
            (place(46.95, 7.44), vec![via("st:st", 12 * 3600 + 1)]),
            (place(46.95, 7.44), vec![via("st:st", 6 * 3600), via("st:st", 6 * 3600 + 1)]),
            (place(46.95, 7.44), vec![via("8507000", 0)]),
            (place(46.95, 7.44), vec![via("st:nope", 0)]),
            // the journey's own end
            (to_st.clone(), vec![via("st:st", 0)]),
        ] {
            let e = s.plan(plan(to, v.clone())).await.err();
            assert!(e.is_some_and(|e| e.code() == tonic::Code::InvalidArgument && e.message().contains("station")), "{v:?}");
        }
        // three, stayed at for half a day together: asked (and nothing found in a timetable without trips)
        assert_eq!(code(s.plan(plan(place(46.95, 7.44), vec![via("st:st", 4 * 3600); 3])).await), None);
        // any place (engines with "via_place"), its station id left out or ignored; not a place a few metres from an end
        assert!(s.get_meta(Request::new(pb::MetaRequest {})).await.unwrap().into_inner().features.iter().any(|f| f == "via_place"));
        let at = |p: Option<pb::PlaceRef>, station: &str| pb::Via { station: station.into(), stay_s: 600, place: p };
        assert_eq!(code(s.plan(plan(place(46.95, 7.44), vec![at(place(46.96, 7.45), ""), at(to_st.clone(), "8507000")])).await), None);
        for v in [at(place(46.95002, 7.44002), "st:st"), at(Some(pb::PlaceRef::default()), "st:st"), at(place(0.0, 0.0), "")] {
            assert_eq!(code(s.plan(plan(place(46.95, 7.44), vec![v.clone()])).await), Some(tonic::Code::InvalidArgument), "{v:?}");
        }
    }

    #[tokio::test]
    async fn a_plan_through_a_place_walks_to_it_and_on() {
        // `t1` and `t2`, today at 10:00 and 10:30 from `q` (Bern), ten minutes later at `b` and ten more at `c`
        let s = svc_of(|tt| {
            for (id, lat) in [("b", 46.96), ("c", 47.06)] {
                let (pos, n) = (LatLon::from_deg(lat, 7.439), tt.stops.len() as u32);
                tt.stations.push(Station { gtfs_id: id.into(), name: id.into(), pos, didok: 0, stops: vec![n], weight: 1, modes: 0 });
                tt.stops.push(Stop { gtfs_id: id.into(), station: n, pos, ..tt.stops[0].clone() });
            }
            tt.strings.push("t1");
            tt.strings.push("t2");
            tt.agencies = vec![Agency { gtfs_id: "a".into(), name: "A".into() }];
            tt.lines = vec![Line { gtfs_route_id: "1".into(), name: "1".into(), category: String::new(), mode: Mode::Bus, route_type: 0, agency: 0 }];
            tt.patterns = vec![Pattern { line: 0, stops_off: 0, n_stops: 3, trips_off: 0, n_trips: 2 }].into();
            (tt.pattern_stops, tt.pattern_flags) = (vec![0, 1, 2].into(), vec![0; 3].into());
            let trip = |gtfs_id| Trip { pattern: 0, service: 0, headsign: 0, short_name: 0, gtfs_id, sjyid: 0, flags: 0, headway_s: 0, pad: 0 };
            tt.trips = vec![trip(1), trip(2)].into();
            tt.set_times(&[600, 610, 620, 630, 640, 650].iter().flat_map(|m| [m * 60, m * 60]).collect::<Vec<i32>>());
            tt.service_bits = vec![0b010, 0b010].into();
            (tt.stop_pattern_off, tt.stop_patterns) = (vec![0, 1, 2, 3].into(), vec![(0, 0), (0, 1), (0, 2)].into());
        });
        let today: Date = time::from_unix(now_unix()).0;
        let st = |id: &str| Some(pb::PlaceRef { id: Some(format!("st:{id}")), ..Default::default() });
        let plan = |via: pb::Via| {
            let start = Some(pb::plan_request::Start::From(st("st").unwrap()));
            Request::new(pb::PlanRequest { start, to: st("c"), time: Some(time::to_unix(today, 9 * 3600 + 50 * 60) as u32), via: vec![via], ..Default::default() })
        };
        let walks = |r: &pb::PlanResponse| -> Vec<(i32, String, String)> {
            r.journeys[0].legs.iter().filter_map(|l| match &l.kind {
                Some(pb::leg::Kind::Walk(w)) => Some((w.kind, w.from.as_ref().unwrap().name.clone(), w.to.as_ref().unwrap().name.clone())),
                _ => None,
            }).collect()
        };
        // through the station `b` without a stay: seated through it, as before
        let r = s.plan(plan(pb::Via { place: st("b"), ..Default::default() })).await.unwrap().into_inner();
        assert_eq!((r.journeys[0].arr, walks(&r)), (time::to_unix(today, 620 * 60) as u32, vec![]));
        // a point 30 m from `b`, `c` 11 km on: off there, to the point and back, on with the next bus
        let r = s.plan(plan(pb::Via { place: Some(pb::PlaceRef { pos: coord(46.96, 7.4394), name: Some("Hut".into()), ..Default::default() }), ..Default::default() })).await.unwrap().into_inner();
        assert_eq!(r.journeys[0].arr, time::to_unix(today, 650 * 60) as u32);
        let (to, from) = (pb::WalkKind::ToVia as i32, pb::WalkKind::FromVia as i32);
        assert_eq!(walks(&r), vec![(to, "b".to_string(), "Hut".to_string()), (from, "Hut".to_string(), "b".to_string())]);
    }

    /// `t1` and `t2`, today at 10:00 and 10:30 from `q` (Bern), ten minutes later at `b` and ten more at `c`.
    fn bern_b_c() -> Service {
        bern_b_c_at([600, 610, 620, 630, 640, 650])
    }

    /// [`bern_b_c`], `t1` and `t2` at these minutes of today at `q`, `b` and `c`.
    fn bern_b_c_at(mins: [i32; 6]) -> Service {
        svc_of(|tt| {
            for (id, lat) in [("b", 46.96), ("c", 47.06)] {
                let (pos, n) = (LatLon::from_deg(lat, 7.439), tt.stops.len() as u32);
                tt.stations.push(Station { gtfs_id: id.into(), name: id.into(), pos, didok: 0, stops: vec![n], weight: 1, modes: 0 });
                tt.stops.push(Stop { gtfs_id: id.into(), station: n, pos, ..tt.stops[0].clone() });
            }
            tt.strings.push("t1");
            tt.strings.push("t2");
            tt.agencies = vec![Agency { gtfs_id: "a".into(), name: "A".into() }];
            tt.lines = vec![Line { gtfs_route_id: "1".into(), name: "1".into(), category: String::new(), mode: Mode::Bus, route_type: 0, agency: 0 }];
            tt.patterns = vec![Pattern { line: 0, stops_off: 0, n_stops: 3, trips_off: 0, n_trips: 2 }].into();
            (tt.pattern_stops, tt.pattern_flags) = (vec![0, 1, 2].into(), vec![0; 3].into());
            let trip = |gtfs_id| Trip { pattern: 0, service: 0, headsign: 0, short_name: 0, gtfs_id, sjyid: 0, flags: 0, headway_s: 0, pad: 0 };
            tt.trips = vec![trip(1), trip(2)].into();
            tt.set_times(&mins.iter().flat_map(|m| [m * 60, m * 60]).collect::<Vec<i32>>());
            tt.service_bits = vec![0b010, 0b010].into();
            (tt.stop_pattern_off, tt.stop_patterns) = (vec![0, 1, 2, 3].into(), vec![(0, 0), (0, 1), (0, 2)].into());
        })
    }

    #[tokio::test]
    async fn arriving_by_a_time_two_days_on_through_a_long_stay_takes_tonight_s_last_bus() {
        // the only buses, today at 23:30 and 23:45 to `c`: to be at a point 600 m past it by 00:30 the day after
        // tomorrow through a hut half way, stayed at for 12 h, the 23:45 (the days before the time asked, by the
        // stay, have the stops served)
        let s = bern_b_c_at([1410, 1420, 1430, 1425, 1435, 1445]);
        let today: Date = time::from_unix(now_unix()).0;
        let st = |id: &str| Some(pb::PlaceRef { id: Some(format!("st:{id}")), ..Default::default() });
        let hut = pb::Via { place: Some(pb::PlaceRef { pos: coord(47.06, 7.443), name: Some("Hut".into()), ..Default::default() }), stay_s: 12 * 3600, ..Default::default() };
        let start = Some(pb::plan_request::Start::From(st("st").unwrap()));
        let by = time::to_unix(today + 2, 30 * 60) as u32;
        let req = pb::PlanRequest { start, to: place(47.06, 7.447), time: Some(by), arrive_by: true, via: vec![hut], ..Default::default() };
        let r = s.plan(Request::new(req)).await.unwrap().into_inner();
        let j = r.journeys.last().expect("a journey");
        let ride = j.legs.iter().find_map(|l| match &l.kind {
            Some(pb::leg::Kind::Ride(r)) => Some(r.from.as_ref().unwrap().dep),
            _ => None,
        });
        assert_eq!(ride, Some(Some(time::to_unix(today, 1425 * 60) as u32)));
        assert!(j.arr <= by);
    }

    #[tokio::test]
    async fn a_change_after_a_stay_has_the_stay_less_to_spare() {
        // off `t1` at `b` at 10:10, 29 min there, on with `t2` at 10:40 without a margin: a minute to spare, tight
        let s = bern_b_c();
        let today: Date = time::from_unix(now_unix()).0;
        let st = |id: &str| Some(pb::PlaceRef { id: Some(format!("st:{id}")), ..Default::default() });
        let options = Some(pb::PlanOptions { transfer_margin_s: Some(0), ..Default::default() });
        let via = pb::Via { place: st("b"), stay_s: 29 * 60, ..Default::default() };
        let start = Some(pb::plan_request::Start::From(st("st").unwrap()));
        let req = pb::PlanRequest { start, to: st("c"), time: Some(time::to_unix(today, 9 * 3600 + 50 * 60) as u32), via: vec![via], options, ..Default::default() };
        let r = s.plan(Request::new(req)).await.unwrap().into_inner();
        let j = &r.journeys[0];
        assert_eq!(j.arr, time::to_unix(today, 650 * 60) as u32);
        assert!(j.alerts.iter().any(|a| a.kind == pb::AlertKind::TightChange as i32), "{:?}", j.alerts);
    }

    /// `t1` from `q` (Bern) to `b` and `t2` from `b` to `c`, at `times` (minutes: `t1` at `q` and `b`, `t2` at `b`
    /// and `c`), each on its `days` (bit 0 yesterday) of a week from yesterday.
    fn bern_b_c_on(times: [i32; 4], days: [u64; 2]) -> Service {
        bern_b_c_then(times, days, |_| {})
    }

    /// [`bern_b_c_on`], then `edit`.
    fn bern_b_c_then(times: [i32; 4], days: [u64; 2], edit: impl FnOnce(&mut Timetable)) -> Service {
        svc_of(|tt| {
            tt.n_days = 7;
            for (id, lat) in [("b", 47.06), ("c", 47.18)] {
                let (pos, n) = (LatLon::from_deg(lat, 7.439), tt.stops.len() as u32);
                tt.stations.push(Station { gtfs_id: id.into(), name: id.into(), pos, didok: 0, stops: vec![n], weight: 1, modes: 0 });
                tt.stops.push(Stop { gtfs_id: id.into(), station: n, pos, ..tt.stops[0].clone() });
            }
            tt.strings.push("t1");
            tt.strings.push("t2");
            tt.agencies = vec![Agency { gtfs_id: "a".into(), name: "A".into() }];
            tt.lines = vec![Line { gtfs_route_id: "1".into(), name: "1".into(), category: String::new(), mode: Mode::Bus, route_type: 0, agency: 0 }];
            tt.patterns = vec![Pattern { line: 0, stops_off: 0, n_stops: 2, trips_off: 0, n_trips: 1 }, Pattern { line: 0, stops_off: 2, n_stops: 2, trips_off: 1, n_trips: 1 }].into();
            (tt.pattern_stops, tt.pattern_flags) = (vec![0, 1, 1, 2].into(), vec![0; 4].into());
            let trip = |pattern, service, gtfs_id| Trip { pattern, service, headsign: 0, short_name: 0, gtfs_id, sjyid: 0, flags: 0, headway_s: 0, pad: 0 };
            tt.trips = vec![trip(0, 0, 1), trip(1, 1, 2)].into();
            tt.set_times(&times.iter().flat_map(|m| [m * 60, m * 60]).collect::<Vec<i32>>());
            tt.service_bits = days.to_vec().into();
            (tt.stop_pattern_off, tt.stop_patterns) = (vec![0, 1, 3, 4].into(), vec![(0, 0), (0, 1), (1, 0), (1, 1)].into());
            edit(tt);
        })
    }

    /// From Bern to `c` through `b`, stayed at for each of `stays`, at `when`.
    fn through_b(when: i64, stays: &[u32]) -> pb::PlanRequest {
        let st = |id: &str| Some(pb::PlaceRef { id: Some(format!("st:{id}")), ..Default::default() });
        let via = stays.iter().map(|&stay_s| pb::Via { place: st("b"), stay_s, ..Default::default() }).collect();
        pb::PlanRequest { start: Some(pb::plan_request::Start::From(st("st").unwrap())), to: st("c"), via, time: Some(when as u32), ..Default::default() }
    }

    /// The journeys' departures and arrivals.
    async fn dep_arr(s: &Service, req: pb::PlanRequest) -> Vec<(i64, i64)> {
        s.plan(Request::new(req)).await.unwrap().into_inner().journeys.iter().map(|j| (j.dep as i64, j.arr as i64)).collect()
    }

    #[tokio::test]
    async fn the_stay_at_a_via_station_walked_to_first_is_no_slack_of_the_walk() {
        // walked from the start straight to `b`'s stop (`b` itself a little further on), 10 min there, then `t2`
        let today: Date = time::from_unix(now_unix()).0;
        let s = bern_b_c_then([450, 480, 600, 620], [2, 2], |tt| tt.stops[1].pos = LatLon::from_deg(47.059, 7.439));
        let mut slack = Vec::new();
        for stay in [0, 600] {
            let mut r = through_b(time::to_unix(today, 9 * 3600), &[stay]);
            r.start = Some(pb::plan_request::Start::From(place(47.058, 7.439).unwrap()));
            let j = s.plan(Request::new(r)).await.unwrap().into_inner().journeys.remove(0);
            match &j.legs[0].kind {
                Some(pb::leg::Kind::Walk(w)) => slack.push(w.slack_s),
                other => panic!("{other:?}"),
            }
        }
        assert!(slack[0].is_some());
        assert_eq!(slack[0], slack[1]);
    }

    #[tokio::test]
    async fn the_last_look_ahead_through_a_stay_sees_the_days_of_its_last_second() {
        // asked at 23:59:59: nothing until `t1` 48 h and a second on (midnight, the day after tomorrow), 12 h at `b`,
        // `t2` at 00:20 two days after `t1`'s day, the only ride to `c`: the days looked at reach that far
        let today: Date = time::from_unix(now_unix()).0;
        let s = bern_b_c_on([0, 10, 20, 40], [0b1000, 0b10_0000]);
        let want = vec![(time::to_unix(today + 2, 0), time::to_unix(today + 4, 40 * 60))];
        assert_eq!(dep_arr(&s, through_b(time::to_unix(today, 0) - 1, &[12 * 3600])).await, want);
    }

    #[tokio::test]
    async fn a_ride_of_two_days_ago_past_48_00_is_found_after_the_second_midnight() {
        // `t1` today at 48:10 (00:10 the day after tomorrow) to `b` by 48:20, 10 min there or none, `t2` that day at
        // 02:00: asked for until it leaves, also past the second midnight, and to arrive by its arrival
        let today: Date = time::from_unix(now_unix()).0;
        let s = bern_b_c_on([2890, 2900, 120, 140], [0b10, 0b1000]);
        let want = vec![(time::to_unix(today, 2890 * 60), time::to_unix(today + 2, 140 * 60))];
        for stay in [600, 0] {
            for at in [time::to_unix(today + 2, 0) - 301, time::to_unix(today + 2, 9 * 60), time::to_unix(today + 2, 10 * 60 - 1)] {
                assert_eq!(dep_arr(&s, through_b(at, &[stay])).await, want, "{stay} {at}");
            }
            let by = pb::PlanRequest { arrive_by: true, ..through_b(want[0].1, &[stay]) };
            assert_eq!(dep_arr(&s, by).await, want, "{stay} by");
        }
    }

    #[tokio::test]
    async fn two_via_places_in_a_row_within_a_walk_are_refused() {
        let today: Date = time::from_unix(now_unix()).0;
        let s = bern_b_c_on([540, 555, 615, 630], [2, 2]);
        let one = pb::Via { place: place(47.0605, 7.439), stay_s: 300, ..Default::default() };
        let two = pb::Via { place: place(47.061, 7.439), stay_s: 300, ..Default::default() };
        let req = |via: Vec<pb::Via>| pb::PlanRequest { via, ..through_b(time::to_unix(today, 8 * 3600), &[]) };
        for via in [vec![one.clone()], vec![two.clone()]] {
            assert_eq!(dep_arr(&s, req(via)).await.len(), 1);
        }
        for via in [vec![one.clone(), one.clone()], vec![one, two]] {
            let e = s.plan(Request::new(req(via))).await.unwrap_err();
            assert!(e.code() == tonic::Code::InvalidArgument && e.message().contains("walking distance"), "{e:?}");
        }
    }

    #[tokio::test]
    async fn the_first_ride_two_days_on_through_long_stays_is_found_whenever_asked() {
        // nothing until `t1` in two days at 11:30, `t2` on the night after at 00:20: found by the last look ahead
        // (from 32 h on), whose date is a day further on asked at 11:45 than at 12:00 — its days are looked at too
        let today: Date = time::from_unix(now_unix()).0;
        let s = bern_b_c_on([690, 730, 20, 40], [0b1000, 0b10000]);
        let want = vec![(time::to_unix(today + 2, 690 * 60), time::to_unix(today + 3, 40 * 60))];
        for stays in [vec![12 * 3600], vec![4 * 3600; 3]] {
            for minutes in [720, 705] {
                assert_eq!(dep_arr(&s, through_b(time::to_unix(today, minutes * 60), &stays)).await, want, "{stays:?} at {minutes}");
            }
        }
    }

    #[tokio::test]
    async fn on_board_before_midnight_the_ride_after_a_long_stay_two_nights_on_is_found() {
        // on `t1`, today's 23:45 that is at `b` at 08:30 tomorrow; after 12 h there `t2` leaves at 00:10 the night
        // after: asked for on board at 23:55 as at 00:01
        let today: Date = time::from_unix(now_unix()).0;
        let s = bern_b_c_on([1425, 1950, 10, 20], [0b10, 0b1000]);
        for arrive_by in [false, true] {
            for minutes in [1441, 1435] {
                let onboard = pb::OnboardRef { trip_id: "t1".into(), service_date: time::fmt_date(today), next_seq: Some(1) };
                let req = pb::PlanRequest { start: Some(pb::plan_request::Start::Onboard(onboard)), arrive_by, ..through_b(time::to_unix(today, minutes * 60), &[12 * 3600]) };
                let arr: Vec<i64> = dep_arr(&s, req).await.iter().map(|j| j.1).collect();
                assert_eq!(arr, [time::to_unix(today + 2, 20 * 60)], "arrive by {arrive_by} at {minutes}");
            }
        }
    }

    #[tokio::test]
    async fn yesterday_s_service_past_midnight_is_ridden_to_a_long_stay() {
        // `t1` is yesterday's service at 34:05 (today at 10:05), `t2` today's at 22:30: leaving at 09:59 as at 10:00,
        // on the page before tonight, and arriving by 22:40
        let today: Date = time::from_unix(now_unix()).0;
        let s = bern_b_c_on([2045, 2055, 1350, 1360], [0b1, 0b10]);
        let want = vec![(time::to_unix(today, 605 * 60), time::to_unix(today, 1360 * 60))];
        for (minutes, earlier, arrive_by) in [(599, false, false), (600, false, false), (1441, true, false), (1360, false, true)] {
            let at = time::to_unix(today, minutes * 60);
            let req = pb::PlanRequest { arrive_by, page: earlier.then(|| format!("e:{at}")), ..through_b(at, &[12 * 3600]) };
            assert_eq!(dep_arr(&s, req).await, want, "at {minutes}, earlier {earlier}, arrive by {arrive_by}");
        }
    }

    #[tokio::test]
    async fn without_a_stay_arriving_by_a_time_searches_back_from_the_day_before() {
        let today: Date = time::from_unix(now_unix()).0;
        // by 07:30 tomorrow: yesterday's `t1` at 42:00 (today at 18:00), `t2` tomorrow at 06:30. (`t1` also
        // runs tomorrow: a stop nothing calls at around the time asked is not searched from)
        let s = bern_b_c_on([2520, 2535, 390, 410], [0b101, 0b100]);
        let req = pb::PlanRequest { arrive_by: true, ..through_b(time::to_unix(today + 1, 450 * 60), &[]) };
        assert_eq!(dep_arr(&s, req).await, [(time::to_unix(today, 18 * 3600), time::to_unix(today + 1, 410 * 60))]);
    }

    #[tokio::test]
    async fn without_a_stay_an_earlier_page_s_last_search_is_from_the_day_before() {
        let today: Date = time::from_unix(now_unix()).0;
        // the page before 08:00: its last search is from yesterday, which knows no service of tomorrow's (`t2` at 00:20)
        let s = bern_b_c_on([435, 450, 20, 40], [0b10, 0b100]);
        let at = time::to_unix(today, 8 * 3600);
        let req = pb::PlanRequest { page: Some(format!("e:{at}")), ..through_b(at, &[]) };
        assert_eq!(dep_arr(&s, req).await, []);
    }

    #[tokio::test]
    async fn a_ride_to_a_long_stay_is_found_whatever_else_could_still_run() {
        // today's `t1` to `b`, 12 h there, `t2` the night after next at 00:20: also asked while a trip of yesterday's
        // could still run, from a date that does not know `t2`'s day
        let today: Date = time::from_unix(now_unix()).0;
        for (times, asked) in [([1315, 1800, 20, 40], [354, 355, 360, 361]), ([1540, 2170, 20, 40], [579, 580, 730, 731])] {
            let s = bern_b_c_on(times, [0b10, 0b1000]);
            let want = vec![(time::to_unix(today, times[0] * 60), time::to_unix(today + 2, 40 * 60))];
            for minutes in asked {
                let req = through_b(time::to_unix(today, minutes * 60), &[12 * 3600]);
                assert_eq!(dep_arr(&s, req).await, want, "{times:?} at {minutes}");
            }
        }
    }

    #[tokio::test]
    async fn a_late_trip_of_the_night_before_is_ridden_to_a_stay() {
        // yesterday's `t1` at 25:00, over by 25:10, runs 20 min late; 10 min at `b`, `t2` at 02:00
        struct Late(Date, kante_core::TripLive);
        impl kante_core::LiveView for Late {
            fn trip(&self, d: Date, t: kante_core::TripIdx) -> Option<&kante_core::TripLive> {
                (d == self.0 && t == 0).then_some(&self.1)
            }
            fn max_delay(&self) -> i32 {
                20 * 60
            }
        }
        let today: Date = time::from_unix(now_unix()).0;
        let s = bern_b_c_on([1500, 1510, 120, 140], [0b1, 0b10]);
        // (live from its first stop, as the fields' defaults had it)
        let mut late = kante_core::TripLive::from_delays(&[1200; 2], &[1200; 2]);
        (late.observed_pos, late.first_live) = (0, 0);
        s.app.live.write().view = Some(Arc::new(Late(today - 1, late)));
        // (the ride's timetable time, and the delay beside it)
        let want = vec![(time::to_unix(today, 80 * 60), time::to_unix(today, 140 * 60))];
        for (minutes, stay) in [(70, 600), (71, 600), (80, 600), (71, 0)] {
            assert_eq!(dep_arr(&s, through_b(time::to_unix(today, minutes * 60), &[stay])).await, want, "at {minutes}, {stay} s");
        }
        assert_eq!(dep_arr(&s, through_b(time::to_unix(today, 81 * 60), &[600])).await, []);
    }

    #[tokio::test]
    async fn the_best_way_through_a_stay_is_found_at_every_hour() {
        // Every pairing of a ride of `t1` with one of `t2` after the stay, at most two service days apart, against the
        // searches at every third hour: forward the first to arrive of the first sixteen hours with any, back from a
        // time the last to leave.
        let today: Date = time::from_unix(now_unix()).0;
        let (h, days) = (3600, [0b0111_1111, 0b0101_0101]);
        for [dep, arr] in [[60, 90], [700, 760], [1315, 1800], [1540, 2170], [2045, 2055], [2600, 2700]] {
            for on in [20, 720, 1430, 1700, 2500] {
                for days in [[days[0], days[1]], [days[1], days[0]], [days[1], days[1]]] {
                    let s = bern_b_c_on([dep, arr, on, on + 20], days);
                    for stay in [600, 5 * h, 12 * h] {
                        let runs = |t: usize, at: i32| (0..7).filter(move |d| days[t] >> d & 1 == 1).map(move |d| (d, time::to_unix(today - 1 + d, at * 60)));
                        let all: Vec<(i64, i64)> = runs(0, dep).flat_map(|(a, t1)| runs(1, on).filter(move |&(b, t2)| b.abs_diff(a) <= 2 && t2 >= t1 + (arr - dep) as i64 * 60 + stay as i64).map(move |(_, t2)| (t1, t2 + 20 * 60))).collect();
                        for t in (24..72).step_by(3).map(|k| time::to_unix(today - 1, k * h)) {
                            let first = [0, 16, 32].into_iter().find_map(|k| {
                                let in_it = all.iter().filter(|j| (t + k * h as i64..=t + (k + 16) * h as i64).contains(&j.0));
                                in_it.map(|j| j.1).min()
                            });
                            let got = dep_arr(&s, through_b(t, &[stay as u32])).await;
                            assert_eq!(got.iter().map(|j| j.1).min(), first, "{dep} {arr} {on} {days:?} {stay}: from {}", t - time::to_unix(today, 0));
                            let last = all.iter().filter(|j| j.1 <= t && j.0 >= t - (14 * h + stay) as i64).map(|j| j.0).max();
                            let got = dep_arr(&s, pb::PlanRequest { arrive_by: true, ..through_b(t, &[stay as u32]) }).await;
                            assert_eq!(got.iter().map(|j| j.0).max(), last, "{dep} {arr} {on} {days:?} {stay}: by {}", t - time::to_unix(today, 0));
                        }
                    }
                }
            }
        }
    }

    #[tokio::test]
    async fn an_earlier_page_through_a_long_stay_rides_on_the_day_after() {
        // `t1` today at 04:00 from `q` (Bern) to `b`, `t2` from `b` to `c` only tomorrow, at 06:00: leaving before
        // 05:50 through `b`, stayed at for 12 h, on with `t2` (the date searched from reaches on by the stay)
        let s = svc_of(|tt| {
            for (id, lat) in [("b", 46.96), ("c", 47.06)] {
                let (pos, n) = (LatLon::from_deg(lat, 7.439), tt.stops.len() as u32);
                tt.stations.push(Station { gtfs_id: id.into(), name: id.into(), pos, didok: 0, stops: vec![n], weight: 1, modes: 0 });
                tt.stops.push(Stop { gtfs_id: id.into(), station: n, pos, ..tt.stops[0].clone() });
            }
            tt.strings.push("t1");
            tt.strings.push("t2");
            tt.agencies = vec![Agency { gtfs_id: "a".into(), name: "A".into() }];
            tt.lines = vec![Line { gtfs_route_id: "1".into(), name: "1".into(), category: String::new(), mode: Mode::Bus, route_type: 0, agency: 0 }];
            tt.patterns = vec![Pattern { line: 0, stops_off: 0, n_stops: 2, trips_off: 0, n_trips: 1 }, Pattern { line: 0, stops_off: 2, n_stops: 2, trips_off: 1, n_trips: 1 }].into();
            (tt.pattern_stops, tt.pattern_flags) = (vec![0, 1, 1, 2].into(), vec![0; 4].into());
            let trip = |pattern, service, gtfs_id| Trip { pattern, service, headsign: 0, short_name: 0, gtfs_id, sjyid: 0, flags: 0, headway_s: 0, pad: 0 };
            tt.trips = vec![trip(0, 0, 1), trip(1, 1, 2)].into();
            tt.set_times(&[240, 250, 360, 370].iter().flat_map(|m| [m * 60, m * 60]).collect::<Vec<i32>>());
            // (days from yesterday: `t1` today, `t2` tomorrow)
            tt.service_bits = vec![0b010, 0b100].into();
            (tt.stop_pattern_off, tt.stop_patterns) = (vec![0, 1, 3, 4].into(), vec![(0, 0), (0, 1), (1, 0), (1, 1)].into());
        });
        let today: Date = time::from_unix(now_unix()).0;
        let st = |id: &str| Some(pb::PlaceRef { id: Some(format!("st:{id}")), ..Default::default() });
        let start = Some(pb::plan_request::Start::From(st("st").unwrap()));
        let via = vec![pb::Via { place: st("b"), stay_s: 12 * 3600, ..Default::default() }];
        let page = Some(format!("e:{}", time::to_unix(today, 5 * 3600 + 50 * 60)));
        let req = pb::PlanRequest { start, to: st("c"), page, via, ..Default::default() };
        let r = s.plan(Request::new(req)).await.unwrap().into_inner();
        let j = r.journeys.last().expect("a journey");
        assert_eq!((j.dep, j.arr), (time::to_unix(today, 240 * 60) as u32, time::to_unix(today + 1, 370 * 60) as u32));
    }

    #[tokio::test]
    async fn the_stays_at_a_station_after_a_place_are_no_slack_on_the_walk_from_it() {
        // from a point by Bern to a hut (2 min there), then `b` twice (5 min and 1 min there), on with `t2` at 10:40
        let s = bern_b_c();
        let today: Date = time::from_unix(now_unix()).0;
        let st = |id: &str| Some(pb::PlaceRef { id: Some(format!("st:{id}")), ..Default::default() });
        let hut = pb::Via { place: Some(pb::PlaceRef { pos: coord(46.957, 7.439), name: Some("Hut".into()), ..Default::default() }), stay_s: 120, ..Default::default() };
        let via = vec![hut, pb::Via { place: st("b"), stay_s: 300, ..Default::default() }, pb::Via { place: st("b"), stay_s: 60, ..Default::default() }];
        let start = Some(pb::plan_request::Start::From(place(46.955, 7.439).unwrap()));
        let req = pb::PlanRequest { start, to: st("c"), time: Some(time::to_unix(today, 9 * 3600) as u32), via, ..Default::default() };
        let r = s.plan(Request::new(req)).await.unwrap().into_inner();
        let j = &r.journeys[0];
        let ride = j.legs.iter().find_map(|l| match &l.kind {
            Some(pb::leg::Kind::Ride(r)) => r.from.as_ref().unwrap().dep,
            _ => None,
        }).unwrap();
        let from_hut = j.legs.iter().find_map(|l| match &l.kind {
            Some(pb::leg::Kind::Walk(w)) if w.kind == pb::WalkKind::FromVia as i32 => Some(w.clone()),
            _ => None,
        }).unwrap();
        // (no margin asked for)
        assert_eq!(from_hut.slack_s, Some((ride - from_hut.dep) as i32 - from_hut.duration_s as i32 - 360), "{from_hut:?}");
        assert!(from_hut.arr + 360 <= ride);
    }

    #[tokio::test]
    async fn a_place_past_the_last_stop_takes_the_journey_to_an_end_with_no_stop_near() {
        // arriving by 12:30 at a point 4 km past `c`, through a hut half way (35 min from each, within the longest walk
        // of 40 min; no stop within an hour of the end): `t2` to `c`, on foot to the hut, ten minutes there, on foot
        let s = bern_b_c();
        let today: Date = time::from_unix(now_unix()).0;
        let st = |id: &str| Some(pb::PlaceRef { id: Some(format!("st:{id}")), ..Default::default() });
        let hut = pb::Via { place: Some(pb::PlaceRef { pos: coord(47.06, 7.4654), name: Some("Hut".into()), ..Default::default() }), stay_s: 600, ..Default::default() };
        let options = Some(pb::PlanOptions { max_walk_min: Some(40.0), ..Default::default() });
        let start = Some(pb::plan_request::Start::From(st("st").unwrap()));
        let req = pb::PlanRequest { start, to: place(47.06, 7.4917), time: Some(time::to_unix(today, 12 * 3600 + 30 * 60) as u32), arrive_by: true, via: vec![hut], options, ..Default::default() };
        let r = s.plan(Request::new(req)).await.unwrap().into_inner();
        let j = r.journeys.last().expect("a journey");
        let kinds: Vec<i32> = j.legs.iter().filter_map(|l| match &l.kind {
            Some(pb::leg::Kind::Walk(w)) => Some(w.kind),
            _ => None,
        }).collect();
        assert_eq!(kinds, [pb::WalkKind::ToVia as i32, pb::WalkKind::FromVia as i32]);
    }

    #[tokio::test]
    async fn a_plan_through_a_place_walks_straight_from_the_start_and_not_to_its_own_stop() {
        // `t1` and `t2`, today at 10:00 and 10:30 from `q` (Bern), ten minutes later at `b` and ten more at `c`; `t3` at
        // 09:50 from `q` to `x`, 110 m from `b`, at 10:00
        let s = svc_of(|tt| {
            for (id, lat) in [("b", 46.96), ("c", 47.06), ("x", 46.961)] {
                let (pos, n) = (LatLon::from_deg(lat, 7.439), tt.stops.len() as u32);
                tt.stations.push(Station { gtfs_id: id.into(), name: id.into(), pos, didok: 0, stops: vec![n], weight: 1, modes: 0 });
                tt.stops.push(Stop { gtfs_id: id.into(), station: n, pos, ..tt.stops[0].clone() });
            }
            for t in ["t1", "t2", "t3"] {
                tt.strings.push(t);
            }
            tt.agencies = vec![Agency { gtfs_id: "a".into(), name: "A".into() }];
            tt.lines = vec![Line { gtfs_route_id: "1".into(), name: "1".into(), category: String::new(), mode: Mode::Bus, route_type: 0, agency: 0 }];
            tt.patterns = vec![Pattern { line: 0, stops_off: 0, n_stops: 3, trips_off: 0, n_trips: 2 }, Pattern { line: 0, stops_off: 3, n_stops: 2, trips_off: 2, n_trips: 1 }].into();
            (tt.pattern_stops, tt.pattern_flags) = (vec![0, 1, 2, 0, 3].into(), vec![0; 5].into());
            let trip = |pattern, gtfs_id| Trip { pattern, service: 0, headsign: 0, short_name: 0, gtfs_id, sjyid: 0, flags: 0, headway_s: 0, pad: 0 };
            tt.trips = vec![trip(0, 1), trip(0, 2), trip(1, 3)].into();
            tt.set_times(&[600, 610, 620, 630, 640, 650, 590, 600].iter().flat_map(|m| [m * 60, m * 60]).collect::<Vec<i32>>());
            tt.service_bits = vec![0b010; 3].into();
            (tt.stop_pattern_off, tt.stop_patterns) = (vec![0, 2, 3, 4, 5].into(), vec![(0, 0), (1, 0), (0, 1), (0, 2), (1, 1)].into());
        });
        let today: Date = time::from_unix(now_unix()).0;
        let st = |id: &str| Some(pb::PlaceRef { id: Some(format!("st:{id}")), ..Default::default() });
        let walks = |r: &pb::PlanResponse| -> Vec<(i32, String)> {
            r.journeys[0].legs.iter().filter_map(|l| match &l.kind {
                Some(pb::leg::Kind::Walk(w)) => Some((w.kind, w.to.as_ref().unwrap().name.clone())),
                _ => None,
            }).collect()
        };
        let (to, from) = (pb::WalkKind::ToVia as i32, pb::WalkKind::FromVia as i32);
        let at = |m: i32| time::to_unix(today, m * 60) as u32;
        // from a point 600 m from `b`, through one 220 m on from it, 330 m from `b` (both 15 min from Bern): straight
        // there and on to `b` for the 10:10, not by `b` (17 min), which leaves the 10:40
        let hut = pb::Via { place: Some(pb::PlaceRef { pos: coord(46.957, 7.439), name: Some("Hut".into()), ..Default::default() }), ..Default::default() };
        for (arrive_by, t) in [(false, at(9 * 60 + 55)), (true, at(620))] {
            let start = Some(pb::plan_request::Start::From(place(46.955, 7.439).unwrap()));
            let req = pb::PlanRequest { start, to: st("c"), time: Some(t), arrive_by, via: vec![hut.clone()], ..Default::default() };
            let r = s.plan(Request::new(req)).await.unwrap().into_inner();
            assert_eq!(r.journeys[0].arr, at(620), "arrive by: {arrive_by}");
            assert_eq!(walks(&r), vec![(to, "Hut".to_string()), (from, "b".to_string())]);
        }
        // through the station `b` with a stay, walked to from `x` off `t3`: on from `b` at once with `t1`, no walk from
        // the station to its own stop
        let start = Some(pb::plan_request::Start::From(st("st").unwrap()));
        let options = Some(pb::PlanOptions { transfer_margin_s: Some(60), ..Default::default() });
        let req = pb::PlanRequest { start, to: st("c"), time: Some(at(9 * 60 + 45)), via: vec![pb::Via { place: st("b"), stay_s: 300, ..Default::default() }], options, ..Default::default() };
        let r = s.plan(Request::new(req)).await.unwrap().into_inner();
        assert_eq!((r.journeys[0].arr, walks(&r)), (at(620), vec![(to, "b".to_string())]));
        // off `t3` at 10:00, the walk to `b` straight on to `t1` at 10:10: its slack is what the stay and the change's
        // margin leave of the ten minutes
        let to_b = r.journeys[0].legs.iter().find_map(|l| match &l.kind {
            Some(pb::leg::Kind::Walk(w)) => Some(w.clone()),
            _ => None,
        }).unwrap();
        assert_eq!(to_b.slack_s, Some(600 - to_b.duration_s - 300 - 60), "{to_b:?}");
        // through `b` twice, the second time for a minute: that minute is no slack either
        let start = Some(pb::plan_request::Start::From(st("st").unwrap()));
        let twice = vec![pb::Via { place: st("b"), stay_s: 300, ..Default::default() }, pb::Via { place: st("b"), stay_s: 60, ..Default::default() }];
        let options = Some(pb::PlanOptions { transfer_margin_s: Some(60), ..Default::default() });
        let req = pb::PlanRequest { start, to: st("c"), time: Some(at(9 * 60 + 45)), via: twice, options, ..Default::default() };
        let r = s.plan(Request::new(req)).await.unwrap().into_inner();
        assert_eq!((r.journeys[0].arr, walks(&r)), (at(620), vec![(to, "b".to_string())]));
        let to_b = r.journeys[0].legs.iter().find_map(|l| match &l.kind {
            Some(pb::leg::Kind::Walk(w)) => Some(w.clone()),
            _ => None,
        }).unwrap();
        assert_eq!(to_b.slack_s, Some(600 - to_b.duration_s - 300 - 60 - 60), "{to_b:?}");
    }

    #[test]
    fn a_shared_journey_needs_both_ends_and_their_positions() {
        let now = crate::moment::now_unix() as u32;
        assert!(shares::Shared::try_from(shared(now)).is_ok());
        for broken in [
            pb::SharedJourney { from: None, ..shared(now) },
            pb::SharedJourney { to: None, ..shared(now) },
            pb::SharedJourney { to: Some(pb::ShareEnd { pos: None, ..shared(now).to.unwrap() }), ..shared(now) },
        ] {
            assert!(shares::Shared::try_from(broken).is_err());
        }
    }

    #[tokio::test]
    async fn a_journey_shared_over_json_and_over_grpc_is_kept_once() {
        let dir = std::env::temp_dir().join(format!("kante-grpc-shares-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let store = Shares::open(dir.clone(), String::new());
        let now = crate::moment::now_unix() as u32;
        // as the app sent it to /api/share: its positions as a search gave them, its options as it keeps them
        let json = serde_json::json!({
            "from": { "title": "Bern, Bahnhof", "lngLat": [7.4402064999999995, 46.9481075] },
            "to": { "title": "Zürich HB", "lngLat": [8.54021, 47.37806] },
            "mode": "dep", "at": now + 3_600, "rides": "1.TA.91-8-B-j26-1.1.H|2026-12-07|3|5", "description": "IC 8",
            "options": { "walkSpeed": 1.3, "maxWalkMin": 20, "transferMarginS": 120, "stairs": "avoid", "modes": ["rail"] }
        });
        let (a, new) = shares::keep(&store, serde_json::from_value(json).unwrap(), "a").await.unwrap();
        assert!(new);
        let (b, new) = shares::keep(&store, shared(now).try_into().unwrap(), "b").await.unwrap();
        assert_eq!((b, new), (a, false));
        let _ = std::fs::remove_dir_all(&dir);
    }
}
