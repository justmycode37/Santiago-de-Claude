//! The API (kante/proto/kante/v1/engine.proto) over gRPC and gRPC-Web: each call is answered by the same code as the
//! JSON endpoints of `api.rs`, its answer turned into the API's message (`wire.rs`).

use crate::api::{self, ApiError};
use crate::moment::Moment;
use crate::pb::{self, engine_server::Engine};
use crate::shares::{self, Shares};
use crate::state::App;
use crate::{formation, liveapi, wire};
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

/// A time a request carries, checked as every request's is (moment.rs).
fn at(t: u32) -> Result<Moment, Status> {
    Moment::try_from(i64::from(t)).map_err(|e| Status::invalid_argument(e.to_string()))
}

fn at_opt(t: Option<u32>) -> Result<Option<Moment>, Status> {
    t.map(at).transpose()
}

fn ok<T>(v: impl Into<T>) -> Result<Response<T>, Status> {
    Ok(Response::new(v.into()))
}

fn count(n: Option<u32>) -> Option<usize> {
    n.map(|n| n as usize)
}

type VehicleStream = Pin<Box<dyn futures_util::Stream<Item = Result<pb::VehiclesResponse, Status>> + Send>>;

#[tonic::async_trait]
impl Engine for Service {
    async fn get_meta(&self, _: Request<pb::MetaRequest>) -> Result<Response<pb::Meta>, Status> {
        ok(api::meta_of(&self.app))
    }

    async fn search(&self, r: Request<pb::SearchRequest>) -> Result<Response<pb::SearchResponse>, Status> {
        let r = r.into_inner();
        let p = api::SearchParams { q: r.q, lat: r.near.map(|n| n.lat), lon: r.near.map(|n| n.lon), limit: count(r.limit) };
        let res = api::search_of(&self.app, p);
        ok(pb::SearchResponse { results: res.results.into_iter().map(Into::into).collect() })
    }

    async fn reverse(&self, r: Request<pb::ReverseRequest>) -> Result<Response<pb::Place>, Status> {
        let pos = r.into_inner().pos.ok_or_else(|| Status::invalid_argument("pos is required"))?;
        api::reverse_of(&self.app, pos.lat, pos.lon).map(|p| Response::new(p.into())).map_err(refused)
    }

    async fn plan(&self, r: Request<pb::PlanRequest>) -> Result<Response<pb::PlanResponse>, Status> {
        api::plan_of(self.app.clone(), r.into_inner().try_into().map_err(Status::invalid_argument)?).await.map(|p| Response::new(p.into())).map_err(refused)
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
        let p = api::DepParams { station, quay, time: at_opt(r.time)?, limit: count(r.limit) };
        api::departures_of(&self.app, p).map(|d| Response::new(d.into())).map_err(refused)
    }

    async fn get_trip(&self, r: Request<pb::TripRequest>) -> Result<Response<pb::Trip>, Status> {
        let r = r.into_inner();
        api::trip_of(&self.app, r.id, &r.date, at_opt(r.t)?).map(|t| Response::new(t.into())).map_err(refused)
    }

    async fn get_formation(&self, r: Request<pb::FormationRequest>) -> Result<Response<pb::Formation>, Status> {
        let r = r.into_inner();
        match formation::fetch(self.app.clone(), &r.evu, &r.date, &r.train).await {
            Ok(k) if k.status == StatusCode::OK => formation::parse(&k.body).map(Response::new).ok_or_else(|| Status::unavailable("the Train Formation Service's answer is not JSON")),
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
            Some(At::Near(c)) => (p.lat, p.lon) = (Some(c.lat), Some(c.lon)),
            None => {}
        }
        api::due_of(&self.app, p).map(|d| Response::new(d.into())).map_err(refused)
    }

    async fn identify(&self, r: Request<pb::IdentifyRequest>) -> Result<Response<pb::IdentifyResponse>, Status> {
        let r = r.into_inner();
        let pos = r.pos.ok_or_else(|| Status::invalid_argument("pos is required"))?;
        let p = api::IdentifyParams { lat: pos.lat, lon: pos.lon, t: at_opt(r.t)?, line: r.line, headsign: r.headsign, bearing: r.bearing, radius: r.radius, quay: r.quay };
        api::identify_of(self.app.clone(), p).await.map(|i| Response::new(i.into())).map_err(refused)
    }

    async fn r#match(&self, r: Request<pb::MatchRequest>) -> Result<Response<pb::MatchResponse>, Status> {
        let r = r.into_inner();
        let p = api::MatchParams { from: r.from, dep: at(r.dep)?, to: r.to, arr: at_opt(r.arr)?, line: r.line, number: r.number };
        api::match_of(&self.app, p).map(|m| Response::new(m.into())).map_err(refused)
    }

    async fn save_share(&self, r: Request<pb::SharedJourney>) -> Result<Response<pb::SaveShareResponse>, Status> {
        let client = shares::client(&r.metadata().clone().into_headers());
        let s = r.into_inner().into();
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

    #[test]
    fn a_time_out_of_range_is_refused_as_over_json() {
        let now = crate::moment::now_unix() as u32;
        assert_eq!(at(now).map(Moment::unix).ok(), Some(i64::from(now)));
        assert_eq!(at(u32::MAX).unwrap_err().code(), tonic::Code::InvalidArgument);
        let plan = |time, page: Option<&str>| crate::json::PlanRequest::try_from(pb::PlanRequest { time, page: page.map(str::to_string), ..Default::default() }).map(|_| ());
        assert!(plan(Some(now), Some(&format!("l:{now}"))).is_ok());
        assert!(plan(Some(now + 500 * 86_400), None).is_err());
        assert!(plan(None, Some("l:99999999999999")).is_err());
    }
}
