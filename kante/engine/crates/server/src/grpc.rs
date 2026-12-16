//! The API (kante/proto/kante/v1/engine.proto) over gRPC and gRPC-Web: each call is answered by `api.rs`, its answer
//! turned into the API's message (`wire.rs`).

use crate::api::{self, ApiError};
use crate::moment::Moment;
use crate::pb::{self, engine_server::Engine};
use crate::push::{self, Push};
use crate::shares::{self, Shares};
use crate::state::App;
use crate::moment::now_unix;
use crate::{formation, liveapi, liveshares, situations, webpush, wire};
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
    push: Arc<Push>,
}

/// The gRPC service, for `tonic::service::Routes`.
pub fn service(app: Arc<App>, shares: Arc<Shares>, push: Arc<Push>) -> pb::engine_server::EngineServer<Service> {
    pb::engine_server::EngineServer::new(Service { app, shares, push }).max_decoding_message_size(MAX_REQUEST)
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
no_floats!(MetaRequest, SearchRequest, ReverseRequest, DeparturesRequest, TripRequest, FormationRequest, VehiclesRequest, StreamVehiclesRequest, MatchRequest, GetShareRequest, SituationsRequest, WatchTripRequest, UnwatchTripRequest);
no_floats!(UpdateLiveShareRequest, EndLiveShareRequest, GetLiveShareRequest);

impl Finite for pb::CreateLiveShareRequest {
    fn finite(&mut self) {
        self.journey.finite();
    }
}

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
        let res = api::search_of(&self.app, p).map_err(refused)?;
        ok(pb::SearchResponse { results: res.results.into_iter().map(Into::into).collect() })
    }

    async fn reverse(&self, r: Request<pb::ReverseRequest>) -> Result<Response<pb::Place>, Status> {
        let pos = r.into_inner().pos.ok_or_else(|| Status::invalid_argument("pos is required"))?;
        api::reverse_of(&self.app, pos.lat(), pos.lon()).map(|p| Response::new(p.into())).map_err(refused)
    }

    async fn plan(&self, r: Request<pb::PlanRequest>) -> Result<Response<pb::PlanResponse>, Status> {
        let mut r = r.into_inner();
        let lang = r.lang.take().unwrap_or_default();
        let req: crate::model::PlanRequest = r.try_into().map_err(Status::invalid_argument)?;
        // (a further page goes on from a list already given: past the timetable's end it is only empty; one already on
        // board is on a trip the timetable has)
        if req.page.is_none() && req.onboard.is_none() {
            in_timetable(&self.app.tt, req.time.unwrap_or_else(Moment::now))?;
        }
        let mut p: pb::PlanResponse = api::plan_of(self.app.clone(), req).await.map_err(refused)?.into();
        situations::on_plan(&self.app, &mut p, &lang);
        Ok(Response::new(p))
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
        let time = at_opt(r.time)?;
        let p = api::DepParams { station, quay, time, limit: count(r.limit), top_up: count(r.top_up) };
        let mut d: pb::DeparturesResponse = api::departures_of(self.app.clone(), p).await.map_err(refused)?.into();
        situations::on_departures(&self.app, &mut d, time.unwrap_or_else(Moment::now).unix(), r.lang.as_deref().unwrap_or_default());
        Ok(Response::new(d))
    }

    async fn get_trip(&self, r: Request<pb::TripRequest>) -> Result<Response<pb::Trip>, Status> {
        let r = r.into_inner();
        api::trip_of(&self.app, r.id, &r.date, at_opt(r.t)?).map(|t| Response::new(t.into())).map_err(refused)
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

    async fn situations(&self, r: Request<pb::SituationsRequest>) -> Result<Response<pb::SituationsResponse>, Status> {
        let r = r.into_inner();
        for t in [r.from, r.to].into_iter().flatten() {
            at(t)?;
        }
        situations::query(&self.app, r).map(Response::new).map_err(Status::invalid_argument)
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

    async fn watch_trip(&self, r: Request<pb::WatchTripRequest>) -> Result<Response<pb::WatchTripResponse>, Status> {
        let client = shares::client(&r.metadata().clone().into_headers());
        let ask = watch_ask(r.into_inner())?;
        match self.push.watch(ask, &client) {
            Ok((id, expires)) => ok(pb::WatchTripResponse { id, expires_at: u32::try_from(expires).unwrap_or(u32::MAX) }),
            Err(push::Refused::Off) => Err(Status::failed_precondition("this engine sends no push messages")),
            Err(push::Refused::Invalid(why)) => Err(Status::invalid_argument(why)),
            Err(push::Refused::Full(why)) => Err(Status::resource_exhausted(why)),
        }
    }

    async fn unwatch_trip(&self, r: Request<pb::UnwatchTripRequest>) -> Result<Response<pb::UnwatchTripResponse>, Status> {
        self.push.unwatch(&r.into_inner().endpoint);
        ok(pb::UnwatchTripResponse {})
    }

    // ---- live trip sharing (liveshares.rs)

    async fn create_live_share(&self, r: Request<pb::CreateLiveShareRequest>) -> Result<Response<pb::CreateLiveShareResponse>, Status> {
        let client = shares::client(&r.metadata().clone().into_headers());
        let r = r.into_inner();
        let journey = r.journey.ok_or_else(|| Status::invalid_argument("journey is required"))?.try_into().map_err(Status::invalid_argument)?;
        let progress = r.progress.ok_or_else(|| Status::invalid_argument("progress is required"))?;
        let (id, token, ends_at) = self.shares.live.create(journey, progress, &client, now_unix()).map_err(live_refused)?;
        ok(pb::CreateLiveShareResponse { id, token, app: shares::app_of(&self.shares).to_string(), ends_at: ts(ends_at) })
    }

    async fn update_live_share(&self, r: Request<pb::UpdateLiveShareRequest>) -> Result<Response<pb::UpdateLiveShareResponse>, Status> {
        let r = r.into_inner();
        let progress = r.progress.ok_or_else(|| Status::invalid_argument("progress is required"))?;
        let ends_at = self.shares.live.update(&r.id, &r.token, progress, now_unix()).map_err(live_refused)?;
        ok(pb::UpdateLiveShareResponse { ends_at: ts(ends_at) })
    }

    async fn end_live_share(&self, r: Request<pb::EndLiveShareRequest>) -> Result<Response<pb::EndLiveShareResponse>, Status> {
        let r = r.into_inner();
        self.shares.live.end(&r.id, &r.token, now_unix()).map_err(live_refused)?;
        ok(pb::EndLiveShareResponse {})
    }

    async fn get_live_share(&self, r: Request<pb::GetLiveShareRequest>) -> Result<Response<pb::LiveShare>, Status> {
        let id = r.into_inner().id;
        let now = now_unix();
        let v = self.shares.live.view(&id, now).ok_or_else(|| Status::not_found("no such live share"))?;
        // the arrival by the engine's own live times, worked out again at most every 20 s however many follow
        let mut eta = v.eta;
        if v.stale && !v.ended {
            eta = liveshares::last_leg(&v.journey.rides).and_then(|(trip, day, alight)| {
                let t = api::trip_of(&self.app, trip, &day, None).ok()?;
                liveshares::eta_from(&t.calls, t.cancelled, alight, v.progress.tail_s)
            });
            self.shares.live.set_eta(&id, eta, now);
        }
        ok(pb::LiveShare {
            journey: Some(v.journey.into()),
            progress: Some(v.progress),
            started_at: ts(v.started),
            updated_at: ts(v.updated),
            ended: v.ended,
            ends_at: ts(v.ends_at),
            eta: if v.ended { None } else { eta },
        })
    }
}

/// A Unix time as the API carries one.
fn ts(t: i64) -> u32 {
    u32::try_from(t.max(0)).unwrap_or(u32::MAX)
}

fn live_refused(r: liveshares::Refusal) -> Status {
    use liveshares::Refusal;
    match r {
        Refusal::Invalid(msg) => Status::invalid_argument(msg),
        Refusal::Denied => Status::permission_denied("not this live share's token"),
        Refusal::NotFound => Status::not_found("no such live share"),
        Refusal::Ended => Status::failed_precondition("the live share has ended"),
        Refusal::TooMany(msg) => Status::resource_exhausted(msg),
    }
}

/// A WatchTrip request as the push service takes it (push.rs checks it).
fn watch_ask(r: pb::WatchTripRequest) -> Result<push::Ask, Status> {
    let s = r.subscription.ok_or_else(|| Status::invalid_argument("subscription is required"))?;
    let seq = |n: u32| u16::try_from(n).map_err(|_| Status::invalid_argument("seq out of range"));
    let rides = r
        .rides
        .into_iter()
        .map(|w| {
            Ok(push::Ride {
                from_seq: seq(w.from_seq)?,
                to_seq: seq(w.to_seq)?,
                noun: match pb::QuayNoun::try_from(w.noun).unwrap_or_default() {
                    pb::QuayNoun::Track => push::Noun::Platform,
                    pb::QuayNoun::Pier => push::Noun::Pier,
                    _ => push::Noun::Bay,
                },
                trip_id: w.trip_id,
                date: w.service_date,
                line: w.line,
                from_name: w.from_name,
                to_name: w.to_name,
                dep: i64::from(w.dep),
                arr: i64::from(w.arr),
                plat: w.platform,
                delay: w.delay_min,
                seated: w.seated,
                cancel_said: false,
                alight_said: false,
            })
        })
        .collect::<Result<Vec<_>, Status>>()?;
    Ok(push::Ask {
        sub: webpush::Subscription { endpoint: s.endpoint, p256dh: s.p256dh, auth: s.auth },
        rides,
        leave_before_s: r.leave_before_s,
        alight: r.alight,
        changes: r.changes,
        delay_min: r.delay_min,
        lang: r.lang,
        link: r.link,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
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
        Service { app: Arc::new(App::bare(tt)), shares: Shares::open(dir, String::new()), push: Push::off() }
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
        // shutting down (the slots closed): "try again", as the other heavy calls say
        slots.close();
        assert_eq!(s.departures(dep()).await.err().map(|e| e.code()), Some(tonic::Code::Unavailable));
        assert_eq!(s.r#match(matched()).await.err().map(|e| e.code()), Some(tonic::Code::Unavailable));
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
            let req = crate::model::PlanRequest { from: None, to, time: Some(at), arrive_by: false, onboard: Some(onboard), options: Default::default(), page: None };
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
            ("SituationsRequest", decoded::<pb::SituationsRequest>),
            ("WatchTripRequest", decoded::<pb::WatchTripRequest>),
            ("UnwatchTripRequest", decoded::<pb::UnwatchTripRequest>),
            ("CreateLiveShareRequest", decoded::<pb::CreateLiveShareRequest>),
            ("UpdateLiveShareRequest", decoded::<pb::UpdateLiveShareRequest>),
            ("EndLiveShareRequest", decoded::<pb::EndLiveShareRequest>),
            ("GetLiveShareRequest", decoded::<pb::GetLiveShareRequest>),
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

    /// What the app does with a live share: start it, update it, read it as its link does, end it.
    #[tokio::test]
    async fn a_live_share_is_updated_by_its_token_only_and_read_by_anyone() {
        let s = svc();
        let now = now_unix() as u32;
        let progress = |arr: u32| pb::LiveProgress { phase: pb::LivePhase::OnBoard as i32, last_stop: "Olten".into(), arr, aimed_arr: arr, tail_s: 60, ..Default::default() };
        let refused = s.create_live_share(Request::new(pb::CreateLiveShareRequest { journey: Some(shared(now)), progress: None })).await.unwrap_err();
        assert_eq!(refused.code(), tonic::Code::InvalidArgument);
        let made = s
            .create_live_share(Request::new(pb::CreateLiveShareRequest { journey: Some(shared(now)), progress: Some(progress(now + 3_600)) }))
            .await
            .unwrap()
            .into_inner();
        assert_eq!(made.ends_at, now + 3_600 + 1_800);
        let get = || s.get_live_share(Request::new(pb::GetLiveShareRequest { id: made.id.clone() }));
        let seen = get().await.unwrap().into_inner();
        assert_eq!(seen.journey.as_ref().and_then(|j| j.to.as_ref()).map(|e| e.title.as_str()), Some("Zürich HB"));
        assert_eq!(seen.progress.as_ref().map(|p| p.last_stop.as_str()), Some("Olten"));
        assert!(!seen.ended && seen.eta.is_none(), "no arrival of its own for a trip the engine does not have");
        // too soon, the wrong token
        let again = pb::UpdateLiveShareRequest { id: made.id.clone(), token: made.token.clone(), progress: Some(progress(now + 3_700)) };
        assert_eq!(s.update_live_share(Request::new(again)).await.unwrap_err().code(), tonic::Code::ResourceExhausted);
        let wrong = pb::EndLiveShareRequest { id: made.id.clone(), token: "x".repeat(32) };
        assert_eq!(s.end_live_share(Request::new(wrong)).await.unwrap_err().code(), tonic::Code::PermissionDenied);
        s.end_live_share(Request::new(pb::EndLiveShareRequest { id: made.id.clone(), token: made.token.clone() })).await.unwrap();
        assert!(get().await.unwrap().into_inner().ended);
        let none = s.get_live_share(Request::new(pb::GetLiveShareRequest { id: "000000000000".into() })).await.unwrap_err();
        assert_eq!(none.code(), tonic::Code::NotFound);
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
        }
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
    async fn without_a_vapid_key_there_is_no_push() {
        let s = svc();
        let meta = s.get_meta(Request::new(pb::MetaRequest {})).await.unwrap().into_inner();
        assert!(meta.push_key.is_none() && !meta.features.iter().any(|f| f == "push"));
        let sub = pb::PushSubscription {
            endpoint: "https://fcm.googleapis.com/fcm/send/x".into(),
            p256dh: "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4".into(),
            auth: "BTBZMqHH6r4Tts7J_aSIgg".into(),
        };
        let now = now_unix() as u32;
        let ride = pb::WatchedRide { trip_id: "t".into(), service_date: "2027-01-15".into(), from_seq: 1, to_seq: 3, dep: now + 600, arr: now + 1800, ..Default::default() };
        let req = pb::WatchTripRequest { subscription: Some(sub), rides: vec![ride], changes: true, ..Default::default() };
        assert_eq!(s.watch_trip(Request::new(req)).await.unwrap_err().code(), tonic::Code::FailedPrecondition);
        let no_sub = pb::WatchTripRequest { changes: true, ..Default::default() };
        assert_eq!(s.watch_trip(Request::new(no_sub)).await.unwrap_err().code(), tonic::Code::InvalidArgument);
        // taking back a watch there is not is no error
        assert!(s.unwatch_trip(Request::new(pb::UnwatchTripRequest { endpoint: "https://fcm.googleapis.com/fcm/send/x".into() })).await.is_ok());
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
