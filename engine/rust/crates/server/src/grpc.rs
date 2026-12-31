//! gRPC / gRPC-Web service (`engine/proto/kante/v1/engine.proto`), and its codec.

use crate::state::App;
use crate::{formation, liveapi, pb, wire};
use axum::http::StatusCode;
use engine_server::Engine;
use kante_answer::{answers, Finite};
use kante_core::time;
use std::pin::Pin;
use std::sync::Arc;
use tonic::{Request, Response, Status};

/// The gRPC service; its messages are `kante_answer::pb`.
#[allow(clippy::all, clippy::pedantic)]
mod service_code {
    tonic::include_proto!("kante.v1");
}
use service_code::engine_server;

const MAX_REQUEST: usize = 64 * 1024;
const BUILD_COMMIT: Option<&str> = option_env!("KANTE_COMMIT");

fn release() -> Option<String> {
    static RELEASE: std::sync::OnceLock<Option<String>> = std::sync::OnceLock::new();
    RELEASE.get_or_init(|| std::env::current_exe().ok()?.parent()?.file_name()?.to_str().map(str::to_string)).clone()
}

pub fn features(app: &App) -> Vec<&'static str> {
    let mut f = vec![
        "match",
        "due",
        "stream",
        "extras",
        "gtfs-rt",
        "identify",
        "quay-sloid",
        "hills",
        "formation",
        "formation-stops",
        "departures-top-up",
        "via",
        "via_place",
        "choose",
        "said",
        "refresh",
    ];
    let sources = app.search.as_ref().map_or(&[][..], |s| s.sources());
    let has = |name: &str| sources.iter().any(|s| s == name);
    for (on, name) in [
        (app.occupancy.read().loaded(), "occupancy"),
        (app.walks_abroad, "walks-abroad"),
        (app.stations.is_some(), "station-graphs"),
        (app.search.as_ref().is_some_and(|s| s.has_tags()) && has("liechtenstein"), "search-tags"),
        (app.search.as_ref().is_some_and(|s| s.has_tags()) && has("liechtenstein"), "reverse-poi"),
        (has("register"), "search-register"),
        (has("names") && has("localities"), "search-names"),
        (has("pictures"), "search-pictures"),
    ] {
        if on {
            f.push(name);
        }
    }
    f
}

pub struct Service {
    app: Arc<App>,
}

pub fn service(app: Arc<App>) -> engine_server::EngineServer<Service> {
    engine_server::EngineServer::new(Service { app }).max_decoding_message_size(MAX_REQUEST)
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

fn refused(s: kante_answer::Status) -> Status {
    use kante_answer::status::Code;
    match s.code {
        Code::InvalidArgument => Status::invalid_argument(s.message),
        Code::NotFound => Status::not_found(s.message),
        Code::OutOfRange => Status::out_of_range(s.message),
    }
}
/// Does the work once it is its turn, on a thread that may take its time.
async fn heavy_ok<T: Send + 'static>(
    slots: &Arc<tokio::sync::Semaphore>,
    app: &App,
    f: impl FnOnce(&kante_answer::App) -> T + Send + 'static,
) -> Result<Response<T>, Status> {
    let app = app.data.clone();
    liveapi::run_heavy(slots, move || f(&app)).await.map(Response::new).ok_or_else(|| Status::unavailable("try again"))
}
async fn heavy_res<T: Send + 'static>(
    slots: &Arc<tokio::sync::Semaphore>,
    app: &App,
    f: impl FnOnce(&kante_answer::App) -> Result<T, kante_answer::Status> + Send + 'static,
) -> Result<Response<T>, Status> {
    let app = app.data.clone();
    liveapi::run_heavy(slots, move || f(&app))
        .await
        .ok_or_else(|| Status::internal("the request failed"))?
        .map(Response::new)
        .map_err(refused)
}

pub struct Codec<T, U>(tonic_prost::ProstCodec<T, U>);
impl<T, U> Default for Codec<T, U> {
    fn default() -> Self {
        Codec(tonic_prost::ProstCodec::default())
    }
}
impl<T: prost::Message + Send + 'static, U: prost::Message + Default + Finite + Send + 'static> tonic::codec::Codec
    for Codec<T, U>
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
        answers::search(&self.app, r.into_inner()).map(Response::new).map_err(refused)
    }

    async fn reverse(&self, r: Request<pb::ReverseRequest>) -> Result<Response<pb::Place>, Status> {
        answers::reverse(&self.app, r.into_inner()).map(Response::new).map_err(refused)
    }

    async fn plan(&self, r: Request<pb::PlanRequest>) -> Result<Response<pb::PlanResponse>, Status> {
        let plan = Arc::new(answers::Plan::asked(&self.app, r.into_inner()).map_err(refused)?);
        let (a, b) = (plan.clone(), plan.clone());
        // (if it fails, the list is only shorter)
        let besides = async {
            if !plan.has_second() {
                return Ok(Vec::new());
            }
            Ok(heavy_ok(&self.app.plan_slots, &self.app, move |app| b.second(app))
                .await
                .map(Response::into_inner)
                .unwrap_or_default())
        };
        let (res, besides) =
            tokio::try_join!(heavy_res(&self.app.plan_slots, &self.app, move |app| a.trips(app)), besides)?;
        Ok(Response::new(plan.answer(res.into_inner(), besides)))
    }

    async fn plan_walk(&self, r: Request<pb::WalkRequest>) -> Result<Response<pb::Walk>, Status> {
        let work = answers::plan_walk(&self.app, r.into_inner()).map_err(refused)?;
        heavy_res(&self.app.plan_slots, &self.app, work).await
    }

    async fn reach(&self, r: Request<pb::ReachRequest>) -> Result<Response<pb::ReachResponse>, Status> {
        let work = answers::reach(&self.app, r.into_inner()).map_err(refused)?;
        heavy_res(&self.app.plan_slots, &self.app, work).await
    }

    async fn departures(&self, r: Request<pb::DeparturesRequest>) -> Result<Response<pb::DeparturesResponse>, Status> {
        let work = answers::departures(&self.app, r.into_inner()).map_err(refused)?;
        heavy_ok(&self.app.due_slots, &self.app, work).await
    }

    async fn get_trip(&self, r: Request<pb::TripRequest>) -> Result<Response<pb::Trip>, Status> {
        let r = r.into_inner();
        heavy_res(&self.app.due_slots, &self.app, move |app| answers::get_trip(app, r)).await
    }

    async fn refresh(&self, r: Request<pb::RefreshRequest>) -> Result<Response<pb::RefreshResponse>, Status> {
        let work = answers::refresh(&self.app, r.into_inner(), false).map_err(refused)?;
        heavy_res(&self.app.due_slots, &self.app, work).await
    }

    async fn get_formation(&self, r: Request<pb::FormationRequest>) -> Result<Response<pb::Formation>, Status> {
        let asked = r.extensions().get::<crate::limits::Asked>().cloned();
        let r = r.into_inner();
        match formation::fetch(self.app.clone(), asked.as_ref(), &r.evu, &r.date, &r.train).await {
            Ok(k) if k.status == StatusCode::OK => k
                .formation
                .as_deref()
                .cloned()
                .map(Response::new)
                .ok_or_else(|| Status::unavailable("the Train Formation Service's answer is not JSON")),
            Ok(_) => Err(Status::not_found("no formation for this train")),
            Err((StatusCode::SERVICE_UNAVAILABLE, msg)) => Err(Status::failed_precondition(msg)),
            Err((status, msg)) => Err(status_of(status, msg)),
        }
    }

    async fn vehicles(&self, r: Request<pb::VehiclesRequest>) -> Result<Response<pb::VehiclesResponse>, Status> {
        let work = answers::vehicles(&self.app, r.into_inner()).map_err(refused)?;
        heavy_ok(&self.app.heavy, &self.app, work).await
    }

    type StreamVehiclesStream = VehicleStream;

    async fn stream_vehicles(&self, r: Request<pb::StreamVehiclesRequest>) -> Result<Response<VehicleStream>, Status> {
        use futures_util::StreamExt;
        let bbox = answers::vehicle_box(r.into_inner().bbox).map_err(refused)?;
        let slot = liveapi::StreamSlot::take(&self.app)
            .ok_or_else(|| Status::resource_exhausted("too many open streams; ask Vehicles"))?;
        let mut res = Response::new(Box::pin(liveapi::stream(self.app.clone(), bbox, slot).map(Ok)) as VehicleStream);
        res.metadata_mut().insert("x-accel-buffering", tonic::metadata::MetadataValue::from_static("no"));
        Ok(res)
    }

    async fn due(&self, r: Request<pb::DueRequest>) -> Result<Response<pb::DueResponse>, Status> {
        let work = answers::due(&self.app, r.into_inner()).map_err(refused)?;
        heavy_ok(&self.app.due_slots, &self.app, work).await
    }

    async fn identify(&self, r: Request<pb::IdentifyRequest>) -> Result<Response<pb::IdentifyResponse>, Status> {
        let work = answers::identify(&self.app, r.into_inner()).map_err(refused)?;
        heavy_ok(&self.app.heavy, &self.app, work).await
    }

    async fn r#match(&self, r: Request<pb::MatchRequest>) -> Result<Response<pb::MatchResponse>, Status> {
        let work = answers::match_trip(&self.app, r.into_inner()).map_err(refused)?;
        heavy_ok(&self.app.due_slots, &self.app, work).await
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use kante_answer::moment::now_unix;
    use kante_answer::{answers::onboard_of, moment::Moment};
    use kante_core::geo::LatLon;
    use kante_core::time::{self, Date};
    use kante_core::*;

    fn svc_of(edit: impl FnOnce(&mut Timetable)) -> Service {
        let (today, pos) = (time::from_unix(now_unix()).0, LatLon::from_deg(46.949, 7.439));
        let mut tt = Timetable {
            start_date: today - 1,
            n_days: 3,
            service_words: 1,
            strings: [""].into_iter().collect(),
            stations: vec![Station {
                gtfs_id: "st".into(),
                name: "Bern".into(),
                pos,
                didok: 0,
                stops: vec![0],
                weight: 1,
                modes: 0,
            }],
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
        let mut app = kante_answer::App::bare(tt);
        for fp in [&mut app.fp_normal, &mut app.fp_step_free, &mut app.fp_few] {
            fp.off = vec![0; app.tt.stops.len() + 1].into();
        }
        Service { app: Arc::new(App::of(app, Default::default())) }
    }
    fn refused_for_time<T>(r: Result<Response<T>, Status>) -> bool {
        r.err().is_some_and(|s| s.code() == tonic::Code::InvalidArgument && s.message().contains("time out of range"))
    }
    fn far_times() -> [u32; 3] {
        [now_unix() as u32 + 500 * 86_400, 0, u32::MAX]
    }
    fn place(lat: f64, lon: f64) -> Option<pb::PlaceRef> {
        Some(pb::PlaceRef { pos: Some(wire::ll(lat, lon)), ..Default::default() })
    }
    fn plan_req(time: Option<u32>, arrive_by: bool, page: Option<String>) -> Request<pb::PlanRequest> {
        Request::new(pb::PlanRequest {
            start: Some(pb::plan_request::Start::From(place(46.949, 7.439).unwrap())),
            to: place(46.95, 7.44),
            time,
            arrive_by,
            page,
            ..Default::default()
        })
    }

    #[test]
    fn times_are_expected_and_aimed() {
        let quay = pb::Quay {
            id: "q".into(),
            noun: pb::QuayNoun::Edge as i32,
            pos: Some(wire::ll(46.9, 7.4)),
            precision: pb::QuayPrecision::Edge as i32,
            modes: vec![pb::Mode::Tram as i32],
            ..Default::default()
        };
        let p =
            wire::stop_call(3, quay, Some(1000), Some(1060), Some(120), None, None, false, false, true, Some((1, 3)));
        assert_eq!((p.arr, p.aimed_arr, p.dep, p.aimed_dep), (Some(1120), Some(1000), Some(1060), None));
        let (o, q) = (p.occupancy.unwrap(), p.quay.unwrap());
        assert_eq!((o.first(), o.second()), (pb::OccupancyLevel::Low, pb::OccupancyLevel::High));
        assert_eq!(
            (q.pos.unwrap().lat(), q.noun(), q.modes().collect::<Vec<_>>()),
            (46.9, pb::QuayNoun::Edge, vec![pb::Mode::Tram])
        );
    }

    #[test]
    fn a_path_is_an_encoded_polyline_of_1e7_degrees() {
        assert_eq!(
            wire::polyline([(3_850_000, -12_020_000), (4_070_000, -12_095_000), (4_325_200, -12_645_300)]),
            "_p~iF~ps|U_ulLnnqC_mqNvxq`@"
        );
        assert_eq!(
            wire::path(&[[7.4402065, 46.9481075], [7.4402066, 46.9481075]]),
            wire::polyline([(469_481_075, 74_402_065), (469_481_075, 74_402_066)])
        );
        let c = wire::coord([7.4402064999999995, 46.9481075]);
        assert_eq!((c.lat_e7, c.lon_e7, c.lon()), (469_481_075, 74_402_065, 7.4402065));
    }

    #[tokio::test]
    async fn departures_time_range_top_up_and_slots() {
        use pb::departures_request::At;
        let s = svc_of(|_| {});
        let dep = |at: At, time: Option<u32>, top_up: Option<u32>| {
            Request::new(pb::DeparturesRequest { at: Some(at), time, top_up, ..Default::default() })
        };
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
        assert!(s
            .get_meta(Request::new(pb::MetaRequest {}))
            .await
            .unwrap()
            .into_inner()
            .features
            .iter()
            .any(|f| f == "departures-top-up"));

        let slots = s.app.due_slots.clone();
        let all = slots.clone().acquire_many_owned(slots.available_permits() as u32).await.unwrap();
        let dep0 = || dep(At::Station("st".into()), None, None);
        let matched =
            || Request::new(pb::MatchRequest { from: "st:st".into(), dep: now_unix() as u32, ..Default::default() });
        let wait = std::time::Duration::from_millis(100);
        assert!(
            tokio::time::timeout(wait, s.departures(dep0())).await.is_err()
                && tokio::time::timeout(wait, s.r#match(matched())).await.is_err()
        );
        for at in [Some(At::Station("nope".into())), Some(At::Quay("nope".into())), None] {
            let r = tokio::time::timeout(
                wait,
                s.departures(Request::new(pb::DeparturesRequest { at, ..Default::default() })),
            )
            .await
            .unwrap();
            assert_eq!(r.err().map(|e| e.code()), Some(tonic::Code::InvalidArgument));
        }
        let r = tokio::time::timeout(
            wait,
            s.r#match(Request::new(pb::MatchRequest {
                from: "nope".into(),
                dep: now_unix() as u32,
                ..Default::default()
            })),
        )
        .await
        .unwrap();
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
        let due = |t| {
            Request::new(pb::DueRequest {
                at: Some(pb::due_request::At::Station("st:st".into())),
                t: Some(t),
                ..Default::default()
            })
        };
        let identify = |t| {
            Request::new(pb::IdentifyRequest { pos: Some(wire::ll(46.949, 7.439)), t: Some(t), ..Default::default() })
        };
        let matched =
            |dep, arr| Request::new(pb::MatchRequest { from: "st:st".into(), dep, arr, ..Default::default() });
        let walk = |t| {
            Request::new(pb::WalkRequest {
                from: place(46.949, 7.439),
                to: place(46.95, 7.44),
                time: Some(t),
                ..Default::default()
            })
        };
        for t in far_times() {
            assert!(refused_for_time(s.get_trip(trip(t)).await) && refused_for_time(s.vehicles(vehicles(t)).await));
            let ask = pb::RefreshRequest { t: Some(t), ..Default::default() };
            assert!(refused_for_time(s.refresh(Request::new(ask)).await));
            assert!(refused_for_time(s.due(due(t)).await) && refused_for_time(s.identify(identify(t)).await));
            assert!(
                refused_for_time(s.r#match(matched(t, None)).await)
                    && refused_for_time(s.r#match(matched(now, Some(t))).await)
            );
            assert!(
                refused_for_time(s.plan(plan_req(Some(t), false, None)).await)
                    && refused_for_time(s.plan(plan_req(Some(t), true, None)).await)
            );
            assert!(refused_for_time(s.plan(plan_req(None, false, Some(format!("l:{t}")))).await));
            assert!(refused_for_time(s.plan(plan_req(None, false, Some(format!("e:{t}")))).await));
            assert!(refused_for_time(s.plan_walk(walk(t)).await));
        }
        assert!(
            s.vehicles(vehicles(now)).await.is_ok()
                && s.due(due(now)).await.is_ok()
                && s.identify(identify(now)).await.is_ok()
        );
        assert!(
            s.r#match(matched(now, Some(now + 3600))).await.is_ok() && !refused_for_time(s.get_trip(trip(now)).await)
        );
        for page in [format!("l:{now}"), format!("e:{now}")] {
            assert!(!refused_for_time(s.plan(plan_req(None, false, Some(page))).await));
        }
        assert!(
            !refused_for_time(s.plan(plan_req(Some(now), false, None)).await)
                && !refused_for_time(s.plan_walk(walk(now)).await)
        );

        let (today, at_d) =
            (time::from_unix(now_unix()).0, |day: Date, secs: i32| Some(time::to_unix(day, secs) as u32));
        let out = |r: Result<Response<pb::PlanResponse>, Status>| {
            r.err().filter(|s| s.code() == tonic::Code::OutOfRange).map(|s| s.message().to_string())
        };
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
        assert!(
            out(s.plan(plan_req(None, false, Some(format!("l:{}", time::to_unix(today + 5, 3600))))).await).is_none()
        );
    }

    #[tokio::test]
    async fn onboard_date_validation_and_never_rides_from_first_stop() {
        let s = svc_of(|tt| {
            tt.strings.push("t1");
            tt.trips = vec![Trip {
                pattern: 0,
                service: 0,
                headsign: 0,
                short_name: 0,
                gtfs_id: 1,
                sjyid: 0,
                flags: 0,
                headway_s: 0,
                pad: 0,
            }]
            .into();
            tt.service_bits = vec![0b010].into();
        });
        let today = time::from_unix(now_unix()).0;
        let (day, ymd) = (time::fmt_date(today), time::fmt_date(today).replace('-', ""));
        let checked = |trip: &str, date: &str| {
            onboard_of(&s.app, &pb::OnboardRef { trip_id: trip.into(), service_date: date.into(), next_seq: None })
                .map_err(|e| refused(e).code())
        };
        assert_eq!((checked("t1", &day).ok(), checked("t1", &ymd).ok()), (Some((0, today)), Some((0, today))));
        for (trip, d) in [("t1", time::fmt_date(today + 1)), ("t1", time::fmt_date(today - 1)), ("nope", day.clone())] {
            assert_eq!(checked(trip, &d).err(), Some(tonic::Code::NotFound));
        }
        for date in [
            "19700101".into(),
            "20990101".into(),
            "0000-01-01".into(),
            "99991231".into(),
            format!("x{ymd}"),
            format!("{ymd}0"),
            day.replace('-', "/"),
            format!("{}-{}", &ymd[..3], &ymd[3..]),
            ymd[..7].to_string(),
            String::new(),
        ] {
            assert_eq!(checked("t1", &date).err(), Some(tonic::Code::InvalidArgument), "{date}");
        }
        let plan = |trip: &str, date: &str| {
            Request::new(pb::PlanRequest {
                start: Some(pb::plan_request::Start::Onboard(pb::OnboardRef {
                    trip_id: trip.into(),
                    service_date: date.into(),
                    next_seq: Some(1),
                })),
                to: place(46.95, 7.44),
                ..Default::default()
            })
        };
        for (trip, d, want) in [
            ("t1", "19700101".into(), tonic::Code::InvalidArgument),
            ("t1", format!("a{ymd}"), tonic::Code::InvalidArgument),
            ("t1", time::fmt_date(today + 1), tonic::Code::NotFound),
            ("nope", day, tonic::Code::NotFound),
        ] {
            assert_eq!(s.plan(plan(trip, &d)).await.err().map(|e| e.code()), Some(want));
        }

        let s2 = svc_of(|tt| {
            for (id, lat) in [("b", 46.96), ("c", 46.97)] {
                let (pos, n) = (LatLon::from_deg(lat, 7.439), tt.stops.len() as u32);
                tt.stations.push(Station {
                    gtfs_id: id.into(),
                    name: id.into(),
                    pos,
                    didok: 0,
                    stops: vec![n],
                    weight: 1,
                    modes: 0,
                });
                tt.stops.push(Stop { gtfs_id: id.into(), station: n, pos, ..tt.stops[0].clone() });
            }
            tt.strings.push("t1");
            tt.agencies = vec![Agency { gtfs_id: "a".into(), name: "A".into() }];
            tt.lines = vec![Line {
                gtfs_route_id: "1".into(),
                name: "1".into(),
                category: String::new(),
                mode: Mode::Bus,
                route_type: 0,
                agency: 0,
            }];
            tt.patterns = vec![Pattern { line: 0, stops_off: 0, n_stops: 3, trips_off: 0, n_trips: 1 }];
            (tt.pattern_stops, tt.pattern_flags) = (vec![0, 1, 2].into(), vec![0; 3].into());
            tt.trips = vec![Trip {
                pattern: 0,
                service: 0,
                headsign: 0,
                short_name: 0,
                gtfs_id: 1,
                sjyid: 0,
                flags: 0,
                headway_s: 0,
                pad: 0,
            }]
            .into();
            tt.set_times(&[600, 610, 620].iter().flat_map(|m| [m * 60, m * 60]).collect::<Vec<i32>>());
            tt.service_bits = vec![0b010].into();
            (tt.stop_pattern_off, tt.stop_patterns) = (vec![0, 1, 2, 3].into(), vec![(0, 0), (0, 1), (0, 2)].into());
        });
        let at_m = Moment::try_from(time::to_unix(today, 9 * 3600)).unwrap();
        for next_seq in [Some(0), Some(1), None] {
            let req = pb::PlanRequest {
                start: Some(pb::plan_request::Start::Onboard(pb::OnboardRef {
                    trip_id: "t1".into(),
                    service_date: time::fmt_date(today),
                    next_seq,
                })),
                to: Some(pb::PlaceRef { id: Some("st:c".into()), ..Default::default() }),
                ..Default::default()
            };
            let r = s2.app.plan(&req, Some(at_m), None, None).unwrap();
            assert!(!r.journeys.is_empty());
            for j in &r.journeys {
                assert!(j.arr == wire::ts(time::to_unix(today, 620 * 60)) && j.duration_s >= 0);
                for l in &j.legs {
                    if let Some(pb::leg::Kind::Ride(r)) = &l.kind {
                        assert!(
                            r.from.as_ref().unwrap().seq >= 1
                                && r.from.as_ref().unwrap().arr.is_some()
                                && r.to.as_ref().unwrap().arr.is_some()
                        );
                    }
                }
            }
        }
    }

    fn st_ref(id: &str) -> Option<pb::PlaceRef> {
        Some(pb::PlaceRef { id: Some(format!("st:{id}")), ..Default::default() })
    }

    fn bern_b_c_at(mins: [i32; 6]) -> Service {
        svc_of(|tt| {
            for (id, lat) in [("b", 46.96), ("c", 47.06)] {
                let (pos, n) = (LatLon::from_deg(lat, 7.439), tt.stops.len() as u32);
                tt.stations.push(Station {
                    gtfs_id: id.into(),
                    name: id.into(),
                    pos,
                    didok: 0,
                    stops: vec![n],
                    weight: 1,
                    modes: 0,
                });
                tt.stops.push(Stop { gtfs_id: id.into(), station: n, pos, ..tt.stops[0].clone() });
            }
            for s in ["t1", "t2"] {
                tt.strings.push(s);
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
            tt.set_times(&mins.iter().flat_map(|m| [m * 60, m * 60]).collect::<Vec<i32>>());
            tt.service_bits = vec![0b010, 0b010].into();
            (tt.stop_pattern_off, tt.stop_patterns) = (vec![0, 1, 2, 3].into(), vec![(0, 0), (0, 1), (0, 2)].into());
        })
    }

    fn bern_b_c_then(times: [i32; 4], days: [u64; 2], edit: impl FnOnce(&mut Timetable)) -> Service {
        svc_of(|tt| {
            tt.n_days = 7;
            for (id, lat) in [("b", 47.06), ("c", 47.18)] {
                let (pos, n) = (LatLon::from_deg(lat, 7.439), tt.stops.len() as u32);
                tt.stations.push(Station {
                    gtfs_id: id.into(),
                    name: id.into(),
                    pos,
                    didok: 0,
                    stops: vec![n],
                    weight: 1,
                    modes: 0,
                });
                tt.stops.push(Stop { gtfs_id: id.into(), station: n, pos, ..tt.stops[0].clone() });
            }
            for s in ["t1", "t2"] {
                tt.strings.push(s);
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
            tt.patterns = vec![
                Pattern { line: 0, stops_off: 0, n_stops: 2, trips_off: 0, n_trips: 1 },
                Pattern { line: 0, stops_off: 2, n_stops: 2, trips_off: 1, n_trips: 1 },
            ];
            (tt.pattern_stops, tt.pattern_flags) = (vec![0, 1, 1, 2].into(), vec![0; 4].into());
            let trip = |pattern, service, gtfs_id| Trip {
                pattern,
                service,
                headsign: 0,
                short_name: 0,
                gtfs_id,
                sjyid: 0,
                flags: 0,
                headway_s: 0,
                pad: 0,
            };
            tt.trips = vec![trip(0, 0, 1), trip(1, 1, 2)].into();
            tt.set_times(&times.iter().flat_map(|m| [m * 60, m * 60]).collect::<Vec<i32>>());
            tt.service_bits = days.to_vec().into();
            (tt.stop_pattern_off, tt.stop_patterns) =
                (vec![0, 1, 3, 4].into(), vec![(0, 0), (0, 1), (1, 0), (1, 1)].into());
            edit(tt);
        })
    }

    fn through_b(when: i64, stays: &[u32]) -> pb::PlanRequest {
        let via = stays.iter().map(|&stay_s| pb::Via { place: st_ref("b"), stay_s, ..Default::default() }).collect();
        pb::PlanRequest {
            start: Some(pb::plan_request::Start::From(st_ref("st").unwrap())),
            to: st_ref("c"),
            via,
            time: Some(when as u32),
            ..Default::default()
        }
    }

    async fn dep_arr(s: &Service, req: pb::PlanRequest) -> Vec<(i64, i64)> {
        s.plan(Request::new(req))
            .await
            .unwrap()
            .into_inner()
            .journeys
            .iter()
            .map(|j| (i64::from(j.dep), i64::from(j.arr)))
            .collect()
    }

    #[tokio::test]
    async fn flexible_time_plans_from_both_ends_of_the_interval() {
        let s = bern_b_c_at([600, 615, 630, 660, 665, 670]);
        let at = |min| time::to_unix(time::from_unix(now_unix()).0, min * 60) as u32;
        let req = |arrive_by, anchor, span| pb::PlanRequest {
            start: Some(pb::plan_request::Start::From(st_ref("st").unwrap())),
            to: st_ref("c"),
            time: Some(at(anchor)),
            arrive_by,
            choose: Some(pb::Choose { strict_walk: true, window_s: span, ..Default::default() }),
            ..Default::default()
        };
        for q in [req(false, 600, 3600), req(true, 670, 2400)] {
            let answer = s.plan(Request::new(q)).await.unwrap().into_inner();
            assert!(answer.earlier.is_none() && answer.later.is_none());
            let choice = answer.choice.unwrap();
            assert!(choice.ranked);
            assert_eq!(answer.journeys.iter().map(|j| j.dep).collect::<Vec<_>>(), [at(660), at(600)]);
            assert_eq!(choice.best.as_ref(), Some(&answer.journeys[0].id));
        }
        for q in [req(false, 601, 58 * 60), req(true, 669, 38 * 60)] {
            assert!(dep_arr(&s, q).await.is_empty());
        }
        let mut q = req(false, 600, 3600);
        q.time = None;
        assert_eq!(s.plan(Request::new(q)).await.unwrap_err().code(), tonic::Code::InvalidArgument);
        let mut q = req(true, 670, 3600);
        q.page = Some(format!("l:{}", at(600)));
        assert_eq!(s.plan(Request::new(q)).await.unwrap_err().code(), tonic::Code::InvalidArgument);
    }

    #[tokio::test]
    async fn via_validation_places_and_slacks() {
        let s = svc_of(|_| {});
        let feats = s.get_meta(Request::new(pb::MetaRequest {})).await.unwrap().into_inner().features;
        assert!(feats.iter().any(|f| f == "via") && feats.iter().any(|f| f == "via_place"));
        let via = |station: &str, stay_s: u32| pb::Via { station: station.into(), stay_s, place: None };
        let plan = |to: Option<pb::PlaceRef>, via: Vec<pb::Via>| {
            Request::new(pb::PlanRequest {
                start: Some(pb::plan_request::Start::From(place(46.949, 7.439).unwrap())),
                to,
                via,
                ..Default::default()
            })
        };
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
            assert!(
                e.is_some_and(|e| e.code() == tonic::Code::InvalidArgument && e.message().contains("station")),
                "{v:?}"
            );
        }
        assert_eq!(code(s.plan(plan(place(46.95, 7.44), vec![via("st:st", 4 * 3600); 3])).await), None);
        let at_p = |p: Option<pb::PlaceRef>, station: &str| pb::Via { station: station.into(), stay_s: 600, place: p };
        assert_eq!(
            code(s.plan(plan(place(46.95, 7.44), vec![at_p(place(46.96, 7.45), ""), at_p(to_st, "8507000")])).await),
            None
        );
        for v in [
            at_p(place(46.95002, 7.44002), "st:st"),
            at_p(Some(pb::PlaceRef::default()), "st:st"),
            at_p(place(0.0, 0.0), ""),
        ] {
            assert_eq!(
                code(s.plan(plan(place(46.95, 7.44), vec![v.clone()])).await),
                Some(tonic::Code::InvalidArgument),
                "{v:?}"
            );
        }

        // Walks to/from a place via, tight change after stay, station-after-place slack, and far destination via place.
        let (s, today) = (bern_b_c_at([600, 610, 620, 630, 640, 650]), time::from_unix(now_unix()).0);
        let req_v = |via: pb::Via| {
            Request::new(pb::PlanRequest {
                start: Some(pb::plan_request::Start::From(st_ref("st").unwrap())),
                to: st_ref("c"),
                time: Some(time::to_unix(today, 9 * 3600 + 50 * 60) as u32),
                via: vec![via],
                ..Default::default()
            })
        };
        let walk_names = |r: &pb::PlanResponse| -> Vec<(i32, String, String)> {
            r.journeys[0]
                .legs
                .iter()
                .filter_map(|l| match &l.kind {
                    Some(pb::leg::Kind::Walk(w)) => {
                        Some((w.kind, w.from.as_ref().unwrap().name.clone(), w.to.as_ref().unwrap().name.clone()))
                    }
                    _ => None,
                })
                .collect()
        };
        let r = s.plan(req_v(pb::Via { place: st_ref("b"), ..Default::default() })).await.unwrap().into_inner();
        assert_eq!((r.journeys[0].arr, walk_names(&r)), (time::to_unix(today, 620 * 60) as u32, vec![]));
        let hut = pb::Via {
            place: Some(pb::PlaceRef {
                pos: Some(wire::ll(46.96, 7.4394)),
                name: Some("Hut".into()),
                ..Default::default()
            }),
            ..Default::default()
        };
        let r = s.plan(req_v(hut.clone())).await.unwrap().into_inner();
        assert_eq!(
            (r.journeys[0].arr, walk_names(&r)),
            (
                time::to_unix(today, 650 * 60) as u32,
                vec![
                    (pb::WalkKind::ToVia as i32, "b".into(), "Hut".into()),
                    (pb::WalkKind::FromVia as i32, "Hut".into(), "b".into())
                ],
            )
        );
        // What is left at the one change (or before the first ride), told by the legs themselves.
        let left = |j: &pb::Journey, stay: i64| {
            let (mut from, mut walks, mut dep) = (None, 0, None);
            for l in &j.legs {
                match l.kind.as_ref().unwrap() {
                    pb::leg::Kind::Walk(w) if from.is_none() => from = Some(w.arr),
                    pb::leg::Kind::Walk(w) => walks += i64::from(w.duration_s),
                    pb::leg::Kind::Ride(r) if dep.is_none() && from.is_some() => dep = r.from.as_ref().unwrap().dep,
                    pb::leg::Kind::Ride(r) if dep.is_none() => from = r.to.as_ref().unwrap().arr,
                    _ => {}
                }
            }
            Some((i64::from(dep.unwrap()) - i64::from(from.unwrap()) - walks - stay) as i32)
        };
        let c = &r.journeys[0].said.as_ref().unwrap().changes[0];
        assert!(c.level() == pb::ChangeLevel::Ok && c.missed_over_s.is_some());
        assert_eq!(c.spare_s, left(&r.journeys[0], 0));
        // A stay there, at the stop before, and at both, counts once each.
        let at_b = |stay_s| pb::Via { place: st_ref("b"), stay_s, ..Default::default() };
        let at_hut = |stay_s| pb::Via { stay_s, ..hut.clone() };
        for (via, stay) in [
            (vec![at_hut(240)], 240),
            (vec![at_b(180), at_hut(0)], 180),
            (vec![at_b(180), at_hut(240)], 420),
            (vec![at_hut(240), at_b(60)], 300),
        ] {
            let r = s.plan(Request::new(pb::PlanRequest { via, ..req_v(at_b(0)).into_inner() })).await.unwrap();
            let r = r.into_inner();
            still_says(&s, &r).await;
            let j = &r.journeys[0];
            let c = &j.said.as_ref().unwrap().changes[0];
            assert_eq!((c.stay_s, c.spare_s), (stay, left(j, stay.into())));
            assert!(c.spare_s >= Some(0) && c.level() == pb::ChangeLevel::Ok);
        }

        let r = s
            .plan(Request::new(pb::PlanRequest {
                start: Some(pb::plan_request::Start::From(st_ref("st").unwrap())),
                to: st_ref("c"),
                time: Some(time::to_unix(today, 9 * 3600 + 50 * 60) as u32),
                via: vec![pb::Via { place: st_ref("b"), stay_s: 29 * 60, ..Default::default() }],
                options: Some(pb::PlanOptions { transfer_margin_s: Some(0), ..Default::default() }),
                ..Default::default()
            }))
            .await
            .unwrap()
            .into_inner();
        assert_eq!(r.journeys[0].arr, time::to_unix(today, 650 * 60) as u32);
        assert!(r.journeys[0].alerts.iter().any(|a| a.kind == pb::AlertKind::TightChange as i32));
        let said = |r: &pb::PlanResponse| r.journeys[0].said.clone().unwrap().changes;
        assert_eq!(said(&r)[0].level(), pb::ChangeLevel::Tight);
        // The warning goes by the same limit: up to two minutes.
        for (spare, tight) in [(119, true), (120, false)] {
            let mut req = through_b(time::to_unix(today, 9 * 3600 + 50 * 60), &[30 * 60 - spare as u32]);
            req.options = Some(pb::PlanOptions { transfer_margin_s: Some(0), ..Default::default() });
            let r = s.plan(Request::new(req)).await.unwrap().into_inner();
            assert_eq!(said(&r)[0].spare_s, Some(spare));
            let warned = r.journeys[0]
                .alerts
                .iter()
                .any(|a| a.text == format!("Tight change at b: {spare} s to spare after walking"));
            assert_eq!((said(&r)[0].level() == pb::ChangeLevel::Tight, warned), (tight, tight));
        }

        let hut2 = pb::Via {
            place: Some(pb::PlaceRef {
                pos: Some(wire::ll(46.957, 7.439)),
                name: Some("Hut".into()),
                ..Default::default()
            }),
            stay_s: 120,
            ..Default::default()
        };
        let r = s
            .plan(Request::new(pb::PlanRequest {
                start: Some(pb::plan_request::Start::From(place(46.955, 7.439).unwrap())),
                to: st_ref("c"),
                time: Some(time::to_unix(today, 9 * 3600) as u32),
                via: vec![
                    hut2,
                    pb::Via { place: st_ref("b"), stay_s: 300, ..Default::default() },
                    pb::Via { place: st_ref("b"), stay_s: 60, ..Default::default() },
                ],
                ..Default::default()
            }))
            .await
            .unwrap()
            .into_inner();
        let j = &r.journeys[0];
        let ride_dep = j
            .legs
            .iter()
            .find_map(|l| match &l.kind {
                Some(pb::leg::Kind::Ride(r)) => r.from.as_ref()?.dep,
                _ => None,
            })
            .unwrap();
        let from_hut = j
            .legs
            .iter()
            .find_map(|l| match &l.kind {
                Some(pb::leg::Kind::Walk(w)) if w.kind() == pb::WalkKind::FromVia => Some(w.clone()),
                _ => None,
            })
            .unwrap();
        assert_eq!(from_hut.slack_s, Some((ride_dep - from_hut.dep) as i32 - from_hut.duration_s - 360));
        assert!(from_hut.arr + 360 <= ride_dep);
        still_says(&s, &r).await;
        let said = j.said.as_ref().unwrap();
        let first = said.first.as_ref().unwrap();
        assert_eq!((first.stay_s, first.spare_s, said.changes.len()), (480, left(j, 480), 0));

        let far_hut = pb::Via {
            place: Some(pb::PlaceRef {
                pos: Some(wire::ll(47.06, 7.4654)),
                name: Some("Hut".into()),
                ..Default::default()
            }),
            stay_s: 600,
            ..Default::default()
        };
        let r = s
            .plan(Request::new(pb::PlanRequest {
                start: Some(pb::plan_request::Start::From(st_ref("st").unwrap())),
                to: place(47.06, 7.4917),
                time: Some(time::to_unix(today, 12 * 3600 + 30 * 60) as u32),
                arrive_by: true,
                via: vec![far_hut],
                options: Some(pb::PlanOptions { max_walk_min: Some(40.0), ..Default::default() }),
                ..Default::default()
            }))
            .await
            .unwrap()
            .into_inner();
        let kinds: Vec<i32> = r
            .journeys
            .last()
            .unwrap()
            .legs
            .iter()
            .filter_map(|l| match &l.kind {
                Some(pb::leg::Kind::Walk(w)) => Some(w.kind),
                _ => None,
            })
            .collect();
        assert_eq!(kinds, [pb::WalkKind::ToVia as i32, pb::WalkKind::FromVia as i32]);

        // Straight from start & to station via without own-stop walk; stays are not slack.
        let s_x = svc_of(|tt| {
            for (id, lat) in [("b", 46.96), ("c", 47.06), ("x", 46.961)] {
                let (pos, n) = (LatLon::from_deg(lat, 7.439), tt.stops.len() as u32);
                tt.stations.push(Station {
                    gtfs_id: id.into(),
                    name: id.into(),
                    pos,
                    didok: 0,
                    stops: vec![n],
                    weight: 1,
                    modes: 0,
                });
                tt.stops.push(Stop { gtfs_id: id.into(), station: n, pos, ..tt.stops[0].clone() });
            }
            for t in ["t1", "t2", "t3"] {
                tt.strings.push(t);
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
            tt.patterns = vec![
                Pattern { line: 0, stops_off: 0, n_stops: 3, trips_off: 0, n_trips: 2 },
                Pattern { line: 0, stops_off: 3, n_stops: 2, trips_off: 2, n_trips: 1 },
            ];
            (tt.pattern_stops, tt.pattern_flags) = (vec![0, 1, 2, 0, 3].into(), vec![0; 5].into());
            let trip = |pattern, gtfs_id| Trip {
                pattern,
                service: 0,
                headsign: 0,
                short_name: 0,
                gtfs_id,
                sjyid: 0,
                flags: 0,
                headway_s: 0,
                pad: 0,
            };
            tt.trips = vec![trip(0, 1), trip(0, 2), trip(1, 3)].into();
            tt.set_times(
                &[600, 610, 620, 630, 640, 650, 590, 600].iter().flat_map(|m| [m * 60, m * 60]).collect::<Vec<i32>>(),
            );
            tt.service_bits = vec![0b010; 3].into();
            (tt.stop_pattern_off, tt.stop_patterns) =
                (vec![0, 2, 3, 4, 5].into(), vec![(0, 0), (1, 0), (0, 1), (0, 2), (1, 1)].into());
        });
        let at_m = |m: i32| time::to_unix(today, m * 60) as u32;
        let walks_to = |r: &pb::PlanResponse| -> Vec<(i32, String)> {
            r.journeys[0]
                .legs
                .iter()
                .filter_map(|l| match &l.kind {
                    Some(pb::leg::Kind::Walk(w)) => Some((w.kind, w.to.as_ref().unwrap().name.clone())),
                    _ => None,
                })
                .collect()
        };
        let hut3 = pb::Via {
            place: Some(pb::PlaceRef {
                pos: Some(wire::ll(46.957, 7.439)),
                name: Some("Hut".into()),
                ..Default::default()
            }),
            ..Default::default()
        };
        for (arrive_by, t) in [(false, at_m(9 * 60 + 55)), (true, at_m(620))] {
            let req = pb::PlanRequest {
                start: Some(pb::plan_request::Start::From(place(46.955, 7.439).unwrap())),
                to: st_ref("c"),
                time: Some(t),
                arrive_by,
                via: vec![hut3.clone()],
                ..Default::default()
            };
            let r = s_x.plan(Request::new(req)).await.unwrap().into_inner();
            assert_eq!(
                (r.journeys[0].arr, walks_to(&r)),
                (
                    at_m(620),
                    vec![(pb::WalkKind::ToVia as i32, "Hut".into()), (pb::WalkKind::FromVia as i32, "b".into())]
                )
            );
        }
        for (stays, want_extra) in [(&[300u32][..], 300), (&[300, 60][..], 360)] {
            let via: Vec<_> =
                stays.iter().map(|&stay_s| pb::Via { place: st_ref("b"), stay_s, ..Default::default() }).collect();
            let req = pb::PlanRequest {
                start: Some(pb::plan_request::Start::From(st_ref("st").unwrap())),
                to: st_ref("c"),
                time: Some(at_m(9 * 60 + 45)),
                via,
                options: Some(pb::PlanOptions { transfer_margin_s: Some(60), ..Default::default() }),
                ..Default::default()
            };
            let r = s_x.plan(Request::new(req)).await.unwrap().into_inner();
            assert_eq!((r.journeys[0].arr, walks_to(&r)), (at_m(620), vec![(pb::WalkKind::ToVia as i32, "b".into())]));
            let w = r.journeys[0]
                .legs
                .iter()
                .find_map(|l| match &l.kind {
                    Some(pb::leg::Kind::Walk(w)) => Some(w),
                    _ => None,
                })
                .unwrap();
            assert_eq!(w.slack_s, Some(600 - w.duration_s - want_extra - 60));
            // (what a journey says to be spare leaves the margin asked for in it)
            let c = &r.journeys[0].said.as_ref().unwrap().changes[0];
            assert_eq!((c.spare_s, c.missed_over_s), (w.slack_s.map(|s| s + 60), Some(600 - want_extra)));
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
        let (one, two) = (
            pb::Via { place: place(47.0605, 7.439), stay_s: 300, ..Default::default() },
            pb::Via { place: place(47.061, 7.439), stay_s: 300, ..Default::default() },
        );
        let req_n = |via: Vec<pb::Via>| pb::PlanRequest { via, ..through_b(time::to_unix(today, 8 * 3600), &[]) };
        for v in [vec![one.clone()], vec![two.clone()]] {
            assert_eq!(dep_arr(&s_near, req_n(v)).await.len(), 1);
        }
        for v in [vec![one.clone(), one.clone()], vec![one, two]] {
            let e = s_near.plan(Request::new(req_n(v))).await.unwrap_err();
            assert!(e.code() == tonic::Code::InvalidArgument && e.message().contains("walking distance"));
        }
    }

    /// Every journey brought up to date without any news says the same as before.
    async fn still_says(s: &Service, r: &pb::PlanResponse) {
        let journeys = r.journeys.iter().map(kante_answer::said::hold).collect();
        let now = s.refresh(Request::new(pb::RefreshRequest { journeys, t: None })).await.unwrap().into_inner();
        assert!(!now.said.is_empty() && !now.trips.is_empty());
        assert_eq!(now.said, r.journeys.iter().map(|j| j.said.clone().unwrap()).collect::<Vec<_>>());
    }

    #[tokio::test]
    async fn an_open_journey_is_brought_up_to_date() {
        struct Late(TripLive);
        impl LiveView for Late {
            fn trip(&self, _: Date, t: TripIdx) -> Option<&TripLive> {
                (t == 0).then_some(&self.0)
            }
            fn max_delay(&self) -> i32 {
                600
            }
        }
        let today = time::from_unix(now_unix()).0;
        let s = bern_b_c_then([600, 610, 620, 640], [2, 2], |_| {});
        let plan = through_b(time::to_unix(today, 590 * 60), &[240]);
        let r = s.plan(Request::new(plan)).await.unwrap().into_inner();
        still_says(&s, &r).await;
        let held = kante_answer::said::hold(&r.journeys[0]);
        let ask = |journeys| Request::new(pb::RefreshRequest { journeys, t: None });
        let first = s.refresh(ask(vec![held.clone()])).await.unwrap().into_inner();
        assert!(!first.realtime && first.trips.len() == 2);

        let mut late = TripLive::from_delays(&[420; 2], &[420; 2]);
        (late.observed_pos, late.first_live) = (0, 0);
        s.app.live.write().view = Some(Arc::new(Late(late)));
        // (one with a trip that is no longer known gets the news of the other, and a trip comes once, however its day is written)
        let mut gone = held.clone();
        if let Some(pb::held_leg::Kind::Ride(r)) = &mut gone.legs.last_mut().unwrap().kind {
            r.trip_id = "gone".into();
        }
        let mut again = held.clone();
        if let Some(pb::held_leg::Kind::Ride(r)) = &mut again.legs[0].kind {
            r.service_date = r.service_date.replace('-', "");
        }
        let unsaid = pb::HeldJourney { said: None, ..held.clone() };
        // (the engine on a phone leaves that to the server)
        let here = |j: &pb::HeldJourney| {
            let r = pb::RefreshRequest { journeys: vec![j.clone()], t: None };
            answers::refresh(&s.app, r, true).unwrap()(&s.app.data)
        };
        assert_eq!(here(&gone).unwrap_err().code, kante_answer::status::Code::NotFound);
        assert_eq!(here(&held).unwrap().trips.len(), 2);
        let mut further = held.clone();
        if let Some(pb::held_leg::Kind::Ride(r)) = &mut further.legs.last_mut().unwrap().kind {
            r.to_seq = 99;
        }
        assert_eq!(here(&further).unwrap_err().code, kante_answer::status::Code::NotFound);
        let now = s.refresh(ask(vec![held.clone(), gone, again, unsaid])).await.unwrap().into_inner();
        assert!(now.realtime && now.trips.len() == 2 && now.said.len() == 4);
        assert_eq!((&now.said[1], &now.said[2]), (&now.said[0], &now.said[0]));
        // (of one nothing was said of yet the same, only without the stay asked for)
        assert_eq!((now.said[3].leave, &now.said[3].rides), (now.said[0].leave, &now.said[0].rides));
        assert_eq!((now.said[0].changes[0].stay_s, now.said[3].changes[0].stay_s), (240, 0));
        let (was, is) = (&first.said[0], &now.said[0]);
        assert_eq!((is.leave, is.arrive, is.late_min), (was.leave + 420, was.arrive, Some(7)));
        assert_eq!(is.changes[0].spare_s, was.changes[0].spare_s.map(|s| s - 420));
        assert_eq!((was.changes[0].level(), is.changes[0].level()), (pb::ChangeLevel::Ok, pb::ChangeLevel::Missed));

        let e = s.refresh(ask(vec![held; 60])).await.unwrap_err();
        assert_eq!(e.code(), tonic::Code::InvalidArgument);
    }

    #[tokio::test]
    async fn via_multi_day_stays_onboard_and_late_trips() {
        let today = time::from_unix(now_unix()).0;

        // Arrive-by two days on through 12h stay takes tonight's last bus.
        let s = bern_b_c_at([1410, 1420, 1430, 1425, 1435, 1445]);
        let hut = pb::Via {
            place: Some(pb::PlaceRef {
                pos: Some(wire::ll(47.06, 7.443)),
                name: Some("Hut".into()),
                ..Default::default()
            }),
            stay_s: 12 * 3600,
            ..Default::default()
        };
        let by = time::to_unix(today + 2, 30 * 60) as u32;
        let r = s
            .plan(Request::new(pb::PlanRequest {
                start: Some(pb::plan_request::Start::From(st_ref("st").unwrap())),
                to: place(47.06, 7.447),
                time: Some(by),
                arrive_by: true,
                via: vec![hut],
                ..Default::default()
            }))
            .await
            .unwrap()
            .into_inner();
        still_says(&s, &r).await;
        let j = r.journeys.last().expect("a journey");
        let rdep = j.legs.iter().find_map(|l| match &l.kind {
            Some(pb::leg::Kind::Ride(r)) => Some(r.from.as_ref()?.dep),
            _ => None,
        });
        assert!(rdep == Some(Some(time::to_unix(today, 1425 * 60) as u32)) && j.arr <= by);
        // (one is free after the stay, and there a walk later)
        let [.., pb::Leg { kind: Some(pb::leg::Kind::Walk(to)) }, pb::Leg { kind: Some(pb::leg::Kind::Walk(on)) }] =
            &j.legs[..]
        else {
            panic!("expected two walks at the end")
        };
        let (said, free) = (j.said.as_ref().unwrap(), to.arr + 12 * 3600);
        assert_eq!((said.free_at, said.arrive), (Some(free), (free + on.duration_s as u32 + 30) / 60 * 60));

        // Last look-ahead sees days of its last second; trip past 48:00 found after 2nd midnight; first ride two days on.
        let s = bern_b_c_then([0, 10, 20, 40], [0b1000, 0b10_0000], |_| {});
        assert_eq!(
            dep_arr(&s, through_b(time::to_unix(today, 0) - 1, &[12 * 3600])).await,
            [(time::to_unix(today + 2, 0), time::to_unix(today + 4, 40 * 60))]
        );

        let s = bern_b_c_then([2890, 2900, 120, 140], [0b10, 0b1000], |_| {});
        let want = vec![(time::to_unix(today, 2890 * 60), time::to_unix(today + 2, 140 * 60))];
        for stay in [600, 0] {
            for at in [
                time::to_unix(today + 2, 0) - 301,
                time::to_unix(today + 2, 9 * 60),
                time::to_unix(today + 2, 10 * 60 - 1),
            ] {
                assert_eq!(dep_arr(&s, through_b(at, &[stay])).await, want);
            }
            assert_eq!(dep_arr(&s, pb::PlanRequest { arrive_by: true, ..through_b(want[0].1, &[stay]) }).await, want);
        }

        let s = bern_b_c_then([690, 730, 20, 40], [0b1000, 0b10000], |_| {});
        let want = vec![(time::to_unix(today + 2, 690 * 60), time::to_unix(today + 3, 40 * 60))];
        for stays in [vec![12 * 3600], vec![4 * 3600; 3]] {
            for minutes in [720, 705] {
                assert_eq!(dep_arr(&s, through_b(time::to_unix(today, minutes * 60), &stays)).await, want);
            }
        }

        // Onboard before midnight finds ride after long stay two nights on.
        let s = bern_b_c_then([1425, 1950, 10, 20], [0b10, 0b1000], |_| {});
        for arrive_by in [false, true] {
            for minutes in [1441, 1435] {
                let ob =
                    pb::OnboardRef { trip_id: "t1".into(), service_date: time::fmt_date(today), next_seq: Some(1) };
                let req = pb::PlanRequest {
                    start: Some(pb::plan_request::Start::Onboard(ob)),
                    arrive_by,
                    ..through_b(time::to_unix(today, minutes * 60), &[12 * 3600])
                };
                assert_eq!(
                    dep_arr(&s, req).await.iter().map(|j| j.1).collect::<Vec<_>>(),
                    [time::to_unix(today + 2, 20 * 60)]
                );
            }
        }

        // Yesterday's service past midnight; plain arrive-by / earlier-page day bounds; ride to long stay; earlier page with stay.
        let s = bern_b_c_then([2045, 2055, 1350, 1360], [0b1, 0b10], |_| {});
        let want = vec![(time::to_unix(today, 605 * 60), time::to_unix(today, 1360 * 60))];
        for (minutes, earlier, arrive_by) in
            [(599, false, false), (600, false, false), (1441, true, false), (1360, false, true)]
        {
            let at = time::to_unix(today, minutes * 60);
            assert_eq!(
                dep_arr(
                    &s,
                    pb::PlanRequest {
                        arrive_by,
                        page: earlier.then(|| format!("e:{at}")),
                        ..through_b(at, &[12 * 3600])
                    }
                )
                .await,
                want
            );
        }
        let s = bern_b_c_then([2520, 2535, 390, 410], [0b101, 0b100], |_| {});
        let req = pb::PlanRequest { arrive_by: true, ..through_b(time::to_unix(today + 1, 450 * 60), &[]) };
        assert_eq!(dep_arr(&s, req).await, [(time::to_unix(today, 18 * 3600), time::to_unix(today + 1, 410 * 60))]);
        let s = bern_b_c_then([435, 450, 20, 40], [0b10, 0b100], |_| {});
        let at = time::to_unix(today, 8 * 3600);
        assert_eq!(dep_arr(&s, pb::PlanRequest { page: Some(format!("e:{at}")), ..through_b(at, &[]) }).await, []);
        for (times, asked) in
            [([1315, 1800, 20, 40], [354, 355, 360, 361]), ([1540, 2170, 20, 40], [579, 580, 730, 731])]
        {
            let s = bern_b_c_then(times, [0b10, 0b1000], |_| {});
            let want = vec![(time::to_unix(today, times[0] * 60), time::to_unix(today + 2, 40 * 60))];
            for minutes in asked {
                assert_eq!(dep_arr(&s, through_b(time::to_unix(today, minutes * 60), &[12 * 3600])).await, want);
            }
        }
        let s = bern_b_c_then([240, 250, 360, 370], [0b010, 0b100], |_| {});
        let req = pb::PlanRequest {
            time: None,
            page: Some(format!("e:{}", time::to_unix(today, 5 * 3600 + 50 * 60))),
            ..through_b(0, &[12 * 3600])
        };
        assert_eq!(
            dep_arr(&s, req).await.last(),
            Some(&(time::to_unix(today, 240 * 60), time::to_unix(today + 1, 370 * 60)))
        );

        // Late trip of the night before ridden to a stay.
        struct Late(Date, TripLive);
        impl LiveView for Late {
            fn trip(&self, d: Date, t: TripIdx) -> Option<&TripLive> {
                (d == self.0 && t == 0).then_some(&self.1)
            }
            fn max_delay(&self) -> i32 {
                20 * 60
            }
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
                        let runs = |t: usize, at: i32| {
                            (0..7)
                                .filter(move |d| days[t] >> d & 1 == 1)
                                .map(move |d| (d, time::to_unix(today - 1 + d, at * 60)))
                        };
                        let all: Vec<(i64, i64)> = runs(0, dep)
                            .flat_map(|(a, t1)| {
                                runs(1, on)
                                    .filter(move |&(b, t2)| {
                                        b.abs_diff(a) <= 2 && t2 >= t1 + (arr - dep) as i64 * 60 + stay as i64
                                    })
                                    .map(move |(_, t2)| (t1, t2 + 20 * 60))
                            })
                            .collect();
                        for t in (24..72).step_by(3).map(|k| time::to_unix(today - 1, k * h)) {
                            let first = [0, 16, 32].into_iter().find_map(|k| {
                                all.iter()
                                    .filter(|j| (t + k * h as i64..=t + (k + 16) * h as i64).contains(&j.0))
                                    .map(|j| j.1)
                                    .min()
                            });
                            assert_eq!(
                                dep_arr(&s, through_b(t, &[stay as u32])).await.iter().map(|j| j.1).min(),
                                first
                            );
                            let last =
                                all.iter().filter(|j| j.1 <= t && j.0 >= t - (14 * h + stay) as i64).map(|j| j.0).max();
                            assert_eq!(
                                dep_arr(&s, pb::PlanRequest { arrive_by: true, ..through_b(t, &[stay as u32]) })
                                    .await
                                    .iter()
                                    .map(|j| j.0)
                                    .max(),
                                last
                            );
                        }
                    }
                }
            }
        }
    }

    #[tokio::test]
    async fn a_rescheduled_shared_trip_must_still_fit_the_requested_window() {
        let s = bern_b_c_then([605, 610, 620, 640], [2, 2], |_| {});
        let today = time::from_unix(now_unix()).0;
        let at = |min| time::to_unix(today, min * 60) as u32;
        let rides = format!("st:st|{}|st:b|1 st:b|{}|st:c|1", at(600), at(620));
        for (window_s, fits) in [(300, true), (299, false)] {
            let mut req = through_b(i64::from(at(600)), &[]);
            req.choose = Some(pb::Choose {
                wanted: Some(pb::Wanted { rides: rides.clone() }),
                window_s,
                strict_walk: true,
                less_walking: true,
                ..Default::default()
            });
            let r = s.plan(Request::new(req)).await.unwrap().into_inner();
            let choice = r.choice.unwrap();
            assert!(choice.ranked);
            assert_eq!(choice.changes.len(), 1);
            assert_eq!(choice.changes[0].dep_now, Some(at(605)));
            assert_eq!(choice.wanted.is_some(), fits);
            assert_eq!(choice.best, choice.wanted);
            assert_eq!(!r.journeys.is_empty(), fits);
        }
    }

    /// docs/shared-trips.md: with any other timetable than the one it was planned with, a trip is the same trains again or it is said what has changed.
    #[tokio::test]
    async fn journey_preview_uses_the_current_timetable_without_a_saved_trip() {
        use axum::{
            body::{to_bytes, Body},
            http::Request,
        };
        use tower::ServiceExt;
        let today = time::from_unix(now_unix()).0;
        let at = time::to_unix(today, 600 * 60);
        let end = |id: &str| kante_share::End { id: Some(id.into()), ..Default::default() };
        let trip = kante_share::Trip {
            from: end("st:st"),
            to: end("st:c"),
            rides: Some(format!("st:st|{at}|st:b|1 st:b|{}|st:c|1", at + 1200)),
            at: at as u32,
            arrive_by: false,
            via: vec![],
        };
        let path = kante_share::send(&trip).unwrap();
        let preview = |days, path: String| async move {
            let s = bern_b_c_then([605, 610, 620, 640], days, |tt| tt.stations[2].name = "C & <D>".into());
            let req = Request::builder().uri(path).body(Body::empty()).unwrap();
            crate::preview::routes(s.app).oneshot(req).await.unwrap()
        };
        let res = preview([2, 2], path.clone()).await;
        assert_eq!(res.status(), StatusCode::OK);
        assert_eq!(res.headers()["referrer-policy"], "no-referrer");
        let html = |r: axum::response::Response| async {
            String::from_utf8(to_bytes(r.into_body(), 8192).await.unwrap().to_vec()).unwrap()
        };
        let body = html(res).await;
        assert!(body.contains(r#"property="og:title" content="Bern → C &amp; &lt;D&gt;""#), "{body}");
        assert!(body.contains("10:05 – 10:40 · 1 → 1"), "{body}");
        let link = format!("Santiago-de-Claude/#{}", &path[3..]);
        assert!(body.contains(&link));
        assert!(body.contains(&format!("{path}.png")) && body.contains("summary_large_image"), "{body}");
        let picture = preview([2, 2], format!("{path}.png")).await;
        assert_eq!(
            (picture.status(), picture.headers()["content-type"].as_bytes()),
            (StatusCode::OK, &b"image/png"[..])
        );
        let png = to_bytes(picture.into_body(), 300_000).await.unwrap();
        assert!(png.starts_with(b"\x89PNG"));
        assert_eq!(preview([2, 0], format!("{path}.png")).await.status(), StatusCode::NOT_FOUND);
        let missing = html(preview([2, 0], path).await).await;
        assert!(missing.contains("icon-512.png"), "{missing}");
        assert!(missing.contains(&link) && missing.contains("Check the current timetable"));
        assert_eq!(preview([2, 2], "/j/j1.bad".into()).await.status(), StatusCode::NOT_FOUND);
    }

    #[tokio::test]
    async fn a_wanted_trip_is_put_together_from_its_rides() {
        let today = time::from_unix(now_unix()).0;
        let at = |minutes: i32| time::to_unix(today, minutes * 60) as u32;
        let sent = format!("st:st|{}|st:b|1 st:b|{}|st:c|~{}", at(600), at(620), kante_share::line_check("1"));
        let ask = |s: &Service, stays: &[u32], arrive_by: bool| {
            let mut req = through_b(time::to_unix(today, if arrive_by { 700 } else { 590 } * 60), stays);
            let wanted = Some(pb::Wanted { rides: sent.clone() });
            (req.arrive_by, req.choose) = (arrive_by, Some(pb::Choose { wanted, ..Default::default() }));
            let plan = kante_answer::answers::Plan::asked(&s.app, req).unwrap();
            let r = plan.answer(plan.trips(&s.app).unwrap(), Vec::new());
            let choice = r.choice.unwrap();
            let trips = |j: &pb::Journey| {
                let ride = |l: &pb::Leg| match l.kind.as_ref()? {
                    pb::leg::Kind::Ride(r) => Some((r.trip_id.clone(), r.from.as_ref()?.dep?)),
                    _ => None,
                };
                (j.legs.iter().filter_map(ride).collect::<Vec<_>>(), j.said.clone().unwrap())
            };
            assert_eq!(choice.best.is_some(), !r.journeys.is_empty());
            let found = r.journeys.iter().find(|j| Some(&j.id) == choice.wanted.as_ref()).map(trips);
            (found, choice.changes)
        };
        let both = |a: i32, b: i32| vec![("t1".to_string(), at(a)), ("t2".to_string(), at(b))];
        let change = |stop: &str, dep: i32, now: Option<i32>| pb::WantedChange {
            stop: stop.into(),
            dep: at(dep),
            dep_now: now.map(at),
            line_now: None,
        };

        // As it was, whichever way it is asked for, and by way of the place where one changes.
        let s = bern_b_c_then([600, 610, 620, 640], [2, 2], |_| {});
        for (stays, arrive_by) in [(&[][..], false), (&[], true), (&[0], false), (&[240], false), (&[240], true)] {
            let (found, changes) = ask(&s, stays, arrive_by);
            let (rides, said) = found.unwrap();
            assert_eq!((rides, changes), (both(600, 620), vec![]));
            assert_eq!((said.leave, said.arrive), (at(600), at(640)));
        }
        // The first is later by now and the change is missed: no search offers that, but it is the trip that was sent.
        let s = bern_b_c_then([605, 625, 620, 640], [2, 2], |_| {});
        let (found, changes) = ask(&s, &[], false);
        let (rides, said) = found.unwrap();
        assert_eq!((rides, changes), (both(605, 620), vec![change("Bern", 600, Some(605))]));
        assert_eq!(said.changes[0].level(), pb::ChangeLevel::Missed);
        let s = bern_b_c_then([600, 619, 620, 640], [2, 2], |_| {});
        assert_eq!(ask(&s, &[], false).0.unwrap().0, both(600, 620));
        // Another time: it is said. Another line at the very minute, the only one there: that is said too.
        let s = bern_b_c_then([600, 610, 634, 640], [2, 2], |_| {});
        assert_eq!(ask(&s, &[], false).1, [change("b", 620, Some(634))]);
        assert_eq!(ask(&s, &[], false).0.unwrap().0, both(600, 634));
        let s = bern_b_c_then([600, 610, 620, 640], [2, 2], |tt| tt.lines[0].name = "7".into());
        let (found, changes) = ask(&s, &[], false);
        let seven = |stop, dep| pb::WantedChange { line_now: Some("7".into()), ..change(stop, dep, Some(dep)) };
        assert_eq!((found.unwrap().0, changes), (both(600, 620), vec![seven("Bern", 600), seven("b", 620)]));
        // Too far off, of another line, or not that day: not another train in its place.
        for (times, days, line) in [
            ([600, 610, 636, 650], [2, 2], "1"),
            ([600, 610, 621, 640], [2, 2], "7"),
            ([600, 610, 620, 640], [2, 4], "1"),
        ] {
            let s = bern_b_c_then(times, days, |tt| tt.lines[0].name = line.into());
            let (found, changes) = ask(&s, &[], false);
            assert_eq!((found, changes.last()), (None, Some(&change("b", 620, None))), "{times:?}");
        }

        // One stays where the last ride ends, before the rest of the way on foot.
        let s = bern_b_c_then([600, 610, 620, 640], [2, 2], |_| {});
        let mut req = through_b(time::to_unix(today, 590 * 60), &[]);
        let place = |lat| Some(pb::PlaceRef { pos: Some(wire::coord([7.439, lat])), ..Default::default() });
        req.to = place(47.183);
        req.via = vec![pb::Via { place: st_ref("c"), stay_s: 600, ..Default::default() }];
        req.choose = Some(pb::Choose { wanted: Some(pb::Wanted { rides: sent.clone() }), ..Default::default() });
        let r = s.plan(Request::new(req)).await.unwrap().into_inner();
        let id = r.choice.unwrap().wanted;
        let last = r.journeys.iter().find(|j| Some(&j.id) == id.as_ref()).unwrap().legs.last().unwrap().clone();
        assert!(matches!(last.kind, Some(pb::leg::Kind::Walk(w)) if w.dep == at(650)));

        // On foot to a place farther off than whoever opens it walks, who would find a bus to it.
        let s = bern_b_c_then([600, 610, 620, 640], [2, 2], |tt| {
            let pos = LatLon::from_deg(47.07, 7.439);
            (tt.stops[2].pos, tt.stations[2].pos) = (pos, pos);
        });
        let mut req = through_b(time::to_unix(today, 590 * 60), &[]);
        req.via = vec![pb::Via { place: place(47.0702), stay_s: 300, ..Default::default() }];
        req.options = Some(pb::PlanOptions { max_walk_min: Some(1.0), ..Default::default() });
        let rides = format!("st:st|{}|st:b|1", at(600));
        req.choose = Some(pb::Choose { wanted: Some(pb::Wanted { rides }), ..Default::default() });
        let r = s.plan(Request::new(req)).await.unwrap().into_inner();
        assert_eq!((r.journeys.len(), r.choice.unwrap().wanted.is_some()), (2, true));

        // One vehicle all the way: one stays seated, though nobody may get off there; not if the next is half a day later.
        for (on, seated) in [(612, true), (612 + 720, false)] {
            let rides = format!("st:st|{}|st:b|1 st:b|{}|st:c|1", at(600), at(on));
            let s = bern_b_c_then([600, 610, on, on + 20], [2, 2], |tt| {
                tt.continuations = vec![Continuation { from: 0, to: 1, service: NONE }].into();
                if seated {
                    tt.pattern_flags = vec![0, FLAG_NO_DROPOFF, FLAG_NO_PICKUP, 0].into();
                }
            });
            let mut req = through_b(time::to_unix(today, 590 * 60), &[]);
            req.choose = Some(pb::Choose { wanted: Some(pb::Wanted { rides }), ..Default::default() });
            let r = s.plan(Request::new(req)).await.unwrap().into_inner();
            let choice = r.choice.unwrap();
            assert_eq!(choice.changes, []);
            let found = r.journeys.iter().find(|j| Some(&j.id) == choice.wanted.as_ref()).unwrap();
            assert_eq!(found.transfers, u32::from(!seated), "{on}");
        }

        // One ride alone, for the card of a trip that was kept.
        let trip = |id: String| async move {
            let s = bern_b_c_then([600, 610, 623, 640], [2, 2], |_| {});
            s.get_trip(Request::new(pb::TripRequest { id, ..Default::default() })).await.map(|t| t.into_inner())
        };
        let t = trip(format!("st:b|{}|st:c|1", at(620))).await.unwrap();
        assert_eq!((t.trip_id.as_str(), t.from_seq, t.to_seq), ("t2", Some(0), Some(1)));
        for (id, code) in [
            (format!("st:b|{}|st:c|1", at(600)), tonic::Code::NotFound),
            (format!("st:b|{}|st:c|1", u32::MAX), tonic::Code::NotFound),
            (sent.clone(), tonic::Code::InvalidArgument),
            ("st:b".into(), tonic::Code::InvalidArgument),
        ] {
            assert_eq!(trip(id).await.unwrap_err().code(), code);
        }
        let named = |station: &str| pb::ReverseRequest { station: Some(station.into()), ..Default::default() };
        assert_eq!(s.reverse(Request::new(named("st:st"))).await.unwrap().into_inner().name, "Bern");
        assert!(s.reverse(Request::new(named("st:none"))).await.is_err());
    }
}
