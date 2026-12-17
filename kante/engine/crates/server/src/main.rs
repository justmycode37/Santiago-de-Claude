//! `kante` — data build pipeline, probe CLI, and HTTP/gRPC server.

mod build;
mod formation;
mod grpc;
mod live;
mod liveapi;
mod plan;
mod shares;
mod state;
mod wire;

pub use build::{clip, manifest};
pub use live::{identify, motion, occupancy, profiles};

/// The API's wire types and gRPC service, generated from `kante/proto/kante/v1/engine.proto`.
pub mod pb {
    #![allow(clippy::all, clippy::pedantic)]
    tonic::include_proto!("kante.v1");
}

/// Checked request timestamps (within ~1 year of now).
pub mod moment {
    use kante_core::hours::WalkTime;
    use kante_core::time::{self, Date, Secs};
    use serde::Deserialize;
    use std::fmt;

    const RANGE_S: u64 = 400 * 86_400;

    #[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Deserialize)]
    #[serde(try_from = "i64")]
    pub struct Moment(i64);

    #[derive(Debug)]
    pub struct OutOfRange;

    impl fmt::Display for OutOfRange {
        fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
            f.write_str("time out of range")
        }
    }
    impl std::error::Error for OutOfRange {}
    impl From<OutOfRange> for String {
        fn from(e: OutOfRange) -> String {
            e.to_string()
        }
    }

    pub fn now_unix() -> i64 {
        std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0)
    }

    impl TryFrom<i64> for Moment {
        type Error = OutOfRange;
        fn try_from(t: i64) -> Result<Moment, OutOfRange> {
            (t.abs_diff(now_unix()) <= RANGE_S).then_some(Moment(t)).ok_or(OutOfRange)
        }
    }

    impl Moment {
        pub fn now() -> Moment {
            Moment(now_unix())
        }
        pub fn unix(self) -> i64 {
            self.0
        }
        pub fn service_time(self) -> (Date, Secs) {
            time::from_unix(self.0)
        }
        pub fn walk_time(self) -> WalkTime {
            WalkTime::from_unix(self.0)
        }
    }
}

use anyhow::{bail, Context, Result};
pub use kante_core::util::Args;
use std::path::PathBuf;
use std::sync::Arc;
use std::time::{Duration, Instant};

#[global_allocator]
static ALLOC: kante_core::mem::CountingAlloc = kante_core::mem::CountingAlloc;

pub fn data_dir(args: &Args) -> PathBuf {
    args.get("data").map(PathBuf::from).or_else(|| std::env::var_os("KANTE_DATA").map(PathBuf::from)).unwrap_or_else(|| PathBuf::from("data"))
}

fn main() -> Result<()> {
    let raw: Vec<String> = std::env::args().skip(1).collect();
    let (cmd, rest) = raw.split_first().map_or(("help", &[][..]), |(c, r)| (c.as_str(), r));
    let args = Args::parse(rest)?;
    match cmd {
        "build" => build::run(&args),
        "clip" => build::clip::run(&args),
        "serve" => serve(&args),
        "probe" => probe::run(&args),
        "features" => features(&args),
        "wikidata-wanted" => wikidata_wanted(&args),
        _ => {
            eprintln!("usage:\n  kante build [--data DIR] [--walk-bbox S,W,N,E] [--only timetable,osm,doors,elevation,links,shapes,search] [--force] [--without-register]\n  kante serve [--data DIR] [--port 8080] [--bind 0.0.0.0] [--app DIR] [--shares DIR] [--share-app URL]\n  kante probe [--url http://127.0.0.1:8080] --meta | --search QUERY\n  kante features [--data DIR]\n  kante wikidata-wanted [--data DIR] [--pbf FILE]");
            Ok(())
        }
    }
}

fn features(args: &Args) -> Result<()> {
    let app = state::App::load(&data_dir(args))?;
    occupancy::load_now(&app);
    println!("features={}", grpc::features(&app).join(","));
    Ok(())
}

fn wikidata_wanted(args: &Args) -> Result<()> {
    use std::io::Write;
    let pbfs = match args.get("pbf") {
        Some(p) => vec![PathBuf::from(p)],
        None => build::extracts(&data_dir(args), false),
    };
    if pbfs.is_empty() || pbfs.iter().any(|p| !p.exists()) {
        bail!("no OpenStreetMap extract ({})", pbfs.iter().map(|p| p.display().to_string()).collect::<Vec<_>>().join(", "));
    }
    let qids = kante_search::wikidata_wanted(&pbfs, &mut |l| eprintln!("  {l}"))?;
    eprintln!("{} Wikidata items", qids.len());
    let mut out = std::io::BufWriter::new(std::io::stdout().lock());
    for q in qids {
        writeln!(out, "{q}")?;
    }
    out.flush()?;
    Ok(())
}

const IDLE_SCRATCH_S: u64 = 60;

fn serve(args: &Args) -> Result<()> {
    let data = data_dir(args);
    let app = Arc::new(state::App::load(&data)?);
    live::start(app.clone());
    profiles::start(app.clone());
    occupancy::start(app.clone());
    warm::start(app.clone());
    std::thread::spawn(|| loop {
        std::thread::sleep(Duration::from_secs(10));
        if kante_core::pool::trim(Duration::from_secs(IDLE_SCRATCH_S)) > 0 {
            #[cfg(all(target_os = "linux", target_env = "gnu"))]
            // SAFETY: malloc_trim only releases free heap memory; no Rust object is touched.
            unsafe {
                libc::malloc_trim(0);
            }
        }
    });
    eprintln!("memory: {}", kante_core::mem::line());
    if kante_core::mem::report() {
        std::thread::spawn(|| loop {
            std::thread::sleep(Duration::from_secs(20));
            eprintln!("mem: {}; {}", kante_core::mem::line(), kante_core::mem::scratch_line());
        });
    }

    let port: u16 = args.get("port").map(str::parse).transpose().context("--port")?.unwrap_or(8080);
    let bind = args.get("bind").unwrap_or("0.0.0.0").to_string();
    let app_dir = PathBuf::from(args.get("app").unwrap_or("app/dist"));
    let shares_dir = args.get("shares").map(PathBuf::from).unwrap_or_else(|| data.join("shares"));
    let share_app = args.get("share-app").map(str::to_string).or_else(|| std::env::var("KANTE_SHARE_APP").ok()).unwrap_or_else(|| shares::DEFAULT_APP.to_string());
    let shares = shares::Shares::open(shares_dir, share_app);

    let rt = tokio::runtime::Builder::new_multi_thread().enable_all().build()?;
    rt.block_on(async move {
        use tower_http::compression::CompressionLayer;
        use tower_http::services::ServeDir;
        let stopping = app.shutdown.clone();
        let grpc_routes = tonic::service::Routes::new(grpc::service(app.clone(), shares.clone())).into_axum_router().layer(tonic_web::GrpcWebLayer::new());
        let mut router = shares::routes(shares).merge(grpc_routes).merge(gone_json_api());
        if app_dir.join("index.html").exists() {
            let index = app_dir.join("index.html");
            let missing = move |uri: axum::http::Uri| {
                let index = index.clone();
                async move { app_fallback(uri.path(), &index) }
            };
            router = router.fallback_service(ServeDir::new(&app_dir).fallback(axum::handler::HandlerWithoutStateExt::into_service(missing)));
        } else {
            eprintln!("note: {} has no index.html; serving the API only (build the app with `npm run build` in app/)", app_dir.display());
            router = router.fallback(|| async { axum::http::StatusCode::NOT_FOUND });
        }
        let cors = tower_http::cors::CorsLayer::permissive().max_age(Duration::from_secs(86_400));
        let router = router.layer(axum::middleware::from_fn(server_timing)).layer(CompressionLayer::new().compress_when(Compressible)).layer(cors);
        let listener = tokio::net::TcpListener::bind((bind.as_str(), port)).await.with_context(|| format!("bind {bind}:{port}"))?;
        eprintln!("listening on http://{bind}:{port}");
        axum::serve(listener, router)
            .with_graceful_shutdown(async move {
                let _ = tokio::signal::ctrl_c().await;
                stopping.send_replace(true);
            })
            .await?;
        Ok(())
    })
}

async fn server_timing(req: axum::extract::Request, next: axum::middleware::Next) -> axum::response::Response {
    use axum::http::HeaderValue;
    let t0 = Instant::now();
    let mut res = next.run(req).await;
    if let Ok(v) = HeaderValue::from_str(&format!("engine;dur={:.1}", t0.elapsed().as_secs_f64() * 1e3)) {
        res.headers_mut().append("server-timing", v);
        res.headers_mut().insert("timing-allow-origin", HeaderValue::from_static("*"));
    }
    res
}

fn gone_json_api() -> axum::Router {
    use axum::http::StatusCode;
    let gone = || async { (StatusCode::SERVICE_UNAVAILABLE, axum::Json(serde_json::json!({ "error": "this server no longer has the JSON API: reload the app" }))) };
    axum::Router::new().route("/api", axum::routing::any(gone)).route("/api/{*rest}", axum::routing::any(gone))
}

#[derive(Clone, Copy)]
struct Compressible;

impl tower_http::compression::Predicate for Compressible {
    fn should_compress<B: axum::body::HttpBody>(&self, res: &axum::http::Response<B>) -> bool {
        let header = |name: &str| res.headers().get(name).and_then(|v| v.to_str().ok()).unwrap_or("");
        if header("content-type").starts_with("application/grpc-web") {
            return header("x-accel-buffering") != "no";
        }
        tower_http::compression::predicate::DefaultPredicate::new().should_compress(res)
    }
}

fn app_fallback(path: &str, index: &std::path::Path) -> axum::response::Response {
    use axum::http::{header, StatusCode};
    use axum::response::IntoResponse;
    if !is_page_address(path) {
        return StatusCode::NOT_FOUND.into_response();
    }
    match std::fs::read(index) {
        Ok(html) => ([(header::CONTENT_TYPE, "text/html; charset=utf-8"), (header::CACHE_CONTROL, "no-cache")], html).into_response(),
        Err(_) => StatusCode::NOT_FOUND.into_response(),
    }
}

fn is_page_address(path: &str) -> bool {
    !path.rsplit('/').next().unwrap_or("").contains('.')
}

// ------------------------------------------------------------------ probe CLI

mod probe {
    use crate::{pb, Args};
    use anyhow::{bail, Context, Result};
    use prost::Message;
    use std::time::Duration;

    pub fn run(args: &Args) -> Result<()> {
        let url = args.get("url").unwrap_or("http://127.0.0.1:8080").trim_end_matches('/').to_string();
        if args.has("meta") {
            let m: pb::Meta = call(&url, "GetMeta", &pb::MetaRequest {}, 5)?;
            for (k, v) in meta_lines(&m) {
                println!("{k}={v}");
            }
        } else if let Some(q) = args.get("search") {
            let r: pb::SearchResponse = call(&url, "Search", &pb::SearchRequest { q: q.to_string(), ..Default::default() }, 10)?;
            println!("results={}", r.results.len());
        } else {
            bail!("kante probe [--url URL] --meta | --search QUERY");
        }
        Ok(())
    }

    pub(super) fn meta_lines(m: &pb::Meta) -> Vec<(&'static str, String)> {
        let c = m.counts.unwrap_or_default();
        let r = m.realtime.clone().unwrap_or_default();
        let one_line = |s: &str| s.replace(['\n', '\r'], " ");
        vec![
            ("valid_from", m.valid_from.clone()),
            ("valid_to", m.valid_to.clone()),
            ("stations", c.stations.to_string()),
            ("trips", c.trips.to_string()),
            ("doors", c.doors.to_string()),
            ("register_doors", c.register_doors.to_string()),
            ("sloped_edges", c.sloped_edges.to_string()),
            ("realtime_enabled", u8::from(r.enabled).to_string()),
            ("realtime_trips", r.trips.unwrap_or(0).to_string()),
            ("realtime_updated_at", r.updated_at.map(|t| t.to_string()).unwrap_or_default()),
            ("realtime_error", one_line(r.error.as_deref().unwrap_or(""))),
            ("commit", m.commit.clone().unwrap_or_default()),
            ("features", m.features.join(",")),
        ]
    }

    fn call<Q: Message, R: Message + Default>(url: &str, method: &str, req: &Q, timeout_s: u64) -> Result<R> {
        let msg = req.encode_to_vec();
        let mut body = Vec::with_capacity(5 + msg.len());
        body.push(0);
        body.extend_from_slice(&(msg.len() as u32).to_be_bytes());
        body.extend_from_slice(&msg);
        let agent: ureq::Agent = ureq::Agent::config_builder().http_status_as_error(false).timeout_global(Some(Duration::from_secs(timeout_s))).build().into();
        let mut res = agent
            .post(format!("{url}/kante.v1.Engine/{method}"))
            .header("content-type", "application/grpc-web+proto")
            .header("x-grpc-web", "1")
            .send(&body[..])
            .with_context(|| format!("{url}: no answer"))?;
        if !res.status().is_success() {
            bail!("{url}: HTTP {}", res.status());
        }
        let header = |k: &str| res.headers().get(k).and_then(|v| v.to_str().ok()).map(str::to_string);
        let (mut status, mut message) = (header("grpc-status"), header("grpc-message"));
        let bytes = res.body_mut().read_to_vec()?;
        let (answer, trailers) = frames(&bytes)?;
        if let Some(t) = trailers {
            let field = |k: &str| t.lines().find_map(|l| l.trim().strip_prefix(k)).map(|v| v.trim().to_string());
            (status, message) = (field("grpc-status:"), field("grpc-message:"));
        }
        match status.as_deref() {
            Some("0") => R::decode(answer.context("an answer without a message")?).context("an answer that is not the message asked for"),
            Some(s) => bail!("{method}: grpc-status {s}: {}", message.unwrap_or_default()),
            None => bail!("{method}: no grpc-status (the answer was cut short)"),
        }
    }

    pub(super) fn frames(mut rest: &[u8]) -> Result<(Option<&[u8]>, Option<String>)> {
        let (mut data, mut trailers) = (None, None);
        while !rest.is_empty() {
            let head = rest.get(..5).context("a frame cut short")?;
            let len = u32::from_be_bytes([head[1], head[2], head[3], head[4]]) as usize;
            let frame = rest.get(5..5 + len).context("a frame cut short")?;
            if head[0] & 1 != 0 {
                bail!("a compressed frame (none was asked for)");
            }
            if head[0] & 0x80 != 0 {
                trailers = Some(String::from_utf8_lossy(frame).into_owned());
            } else if data.replace(frame).is_some() {
                bail!("more than one answer to a unary call");
            }
            rest = &rest[5 + len..];
        }
        Ok((data, trailers))
    }
}

// ------------------------------------------------------------------ warm cache

mod warm {
    use crate::moment::Moment;
    use crate::plan::{far_reach, longest_walk, profile_from};
    use crate::state::{App, Endpoint};
    use crate::{pb, wire};
    use kante_core::{StationIdx, WalkProfile};
    use std::sync::Arc;
    use std::time::{Duration, Instant};

    const STATIONS: usize = 40;
    const MOST: usize = 500;
    const EVERY: Duration = Duration::from_secs(10 * 60);

    pub(super) fn app_options() -> wire::PlanOptions {
        pb::PlanOptions {
            walk_speed: Some(1.306),
            stairs: pb::Stairs::Ok as i32,
            escalators: Some(true),
            wheelchair: Some(false),
            hills: pb::Hills::Normal as i32,
            flatter_changes: Some(true),
            transfer_margin_s: Some(0),
            max_walk_min: Some(20.0),
            ..Default::default()
        }
        .into()
    }

    fn busiest(app: &App, n: usize) -> Vec<StationIdx> {
        let mut st: Vec<StationIdx> = (0..app.tt.stations.len() as StationIdx).collect();
        st.sort_by_key(|&s| (std::cmp::Reverse(app.tt.stations[s as usize].weight), s));
        st.truncate(n);
        st
    }

    pub(super) fn start_at(app: &App, st: StationIdx) -> Option<Endpoint> {
        let c = app.station_place(st).pos?;
        app.resolve(&wire::PlaceRef { lat: Some(c.lat()), lon: Some(c.lon()), ..Default::default() }).ok()
    }

    fn slot(app: &App) -> Option<tokio::sync::OwnedSemaphorePermit> {
        loop {
            match app.plan_slots.clone().try_acquire_owned() {
                Ok(p) => return Some(p),
                Err(tokio::sync::TryAcquireError::NoPermits) => std::thread::sleep(Duration::from_millis(20)),
                Err(tokio::sync::TryAcquireError::Closed) => return None,
            }
        }
    }

    pub fn warm(app: &App, stations: &[StationIdx], at: Moment) -> usize {
        let opt = app_options();
        let profile = WalkProfile { at: Some(at.walk_time()), ..profile_from(&opt) };
        let reach = longest_walk(&opt);
        let far = far_reach(false, &profile, reach, reach);
        let mut n = 0;
        for &st in stations {
            let station = app.station_end(st);
            let point = start_at(app, st);
            for (ep, to_here) in [(Some(&station), true), (Some(&station), false), (point.as_ref(), false)] {
                let Some(ep) = ep else { continue };
                let Some(_slot) = slot(app) else { return n };
                n += app.warm_pair(ep, &profile, reach, far, to_here);
            }
        }
        n
    }

    pub fn start(app: Arc<App>) {
        let n = match std::env::var("KANTE_WARM_STATIONS") {
            Ok(v) => v.trim().parse().unwrap_or_else(|_| {
                eprintln!("warm: KANTE_WARM_STATIONS={v:?} is not a number; {STATIONS} stations");
                STATIONS
            }),
            Err(_) => STATIONS,
        };
        if n > MOST {
            eprintln!("warm: KANTE_WARM_STATIONS={n} is more than {MOST}; {MOST} stations");
        }
        let n = n.min(MOST);
        if n == 0 || app.walk.is_none() {
            return;
        }
        let stations = busiest(&app, n);
        if let Err(e) = std::thread::Builder::new().name("warm".into()).spawn(move || loop {
            let t0 = Instant::now();
            let searched = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| warm(&app, &stations, Moment::now()))).unwrap_or_else(|_| {
                eprintln!("warm: a search panicked; again in {} minutes", EVERY.as_secs() / 60);
                0
            });
            if searched > 0 {
                let (kept, bytes) = app.reaches.lock().warm_size();
                eprintln!("warm: {searched} stop searches of {} stations in {:.1} s ({kept} kept, about {} kB)", stations.len(), t0.elapsed().as_secs_f64(), bytes / 1024);
            }
            std::thread::sleep(EVERY);
        }) {
            eprintln!("warm: no thread: {e}");
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn every_answer_says_how_long_the_server_took() {
        use tower::ServiceExt;
        let slow = || async {
            tokio::time::sleep(Duration::from_millis(20)).await;
            "ok"
        };
        let app = axum::Router::new().route("/slow", axum::routing::get(slow)).layer(axum::middleware::from_fn(server_timing));
        let req = axum::http::Request::builder().uri("/slow").body(axum::body::Body::empty()).unwrap();
        let res = app.oneshot(req).await.unwrap();
        let st = res.headers().get("server-timing").unwrap().to_str().unwrap();
        let ms: f64 = st.strip_prefix("engine;dur=").unwrap().parse().unwrap();
        assert!((20.0..2000.0).contains(&ms), "{st}");
        assert_eq!(res.headers().get("timing-allow-origin").unwrap(), "*");
    }

    #[tokio::test]
    async fn the_json_api_is_unavailable_not_missing() {
        use tower::ServiceExt;
        for (method, path) in [("GET", "/api/meta"), ("POST", "/api/plan"), ("GET", "/api/search?q=bern"), ("GET", "/api")] {
            let req = axum::http::Request::builder().method(method).uri(path).body(axum::body::Body::empty()).unwrap();
            let res = gone_json_api().oneshot(req).await.unwrap();
            assert_eq!(res.status(), axum::http::StatusCode::SERVICE_UNAVAILABLE, "{method} {path}");
        }
    }

    #[test]
    fn page_addresses_fall_back_files_do_not() {
        for page in ["/", "/journey", "/Santiago-de-Claude/", "/settings/addons"] {
            assert!(is_page_address(page), "{page}");
        }
        for file in ["/main-AB12.js", "/chunks/ar-3F2A.js", "/map-places/index.json", "/bern-events.js", "/pricing.css"] {
            assert!(!is_page_address(file), "{file}");
        }
    }

    #[test]
    fn moment_range_and_serde() {
        use moment::{now_unix, Moment};
        let now = now_unix();
        for t in [now, now - 86_400, now + 300 * 86_400] {
            assert_eq!(Moment::try_from(t).map(Moment::unix).ok(), Some(t));
        }
        for t in [now + 500 * 86_400, now - 500 * 86_400, i64::MAX, i64::MIN, 99_999_999_999_999] {
            assert!(Moment::try_from(t).is_err(), "{t}");
        }
        #[derive(serde::Deserialize)]
        struct P {
            t: Option<Moment>,
        }
        let read = |s: &str| serde_json::from_str::<P>(s).map(|p| p.t.map(Moment::unix));
        assert_eq!(read("{}").unwrap(), None);
        assert_eq!(read(&format!("{{\"t\":{now}}}")).unwrap(), Some(now));
        assert!(read("{\"t\":99999999999999}").unwrap_err().to_string().contains("time out of range"));
    }

    #[test]
    fn probe_frames_and_meta() {
        let frame = |flag: u8, b: &[u8]| [vec![flag], (b.len() as u32).to_be_bytes().to_vec(), b.to_vec()].concat();
        let ok = [frame(0, b"abc"), frame(0x80, b"grpc-status: 0\r\n")].concat();
        assert_eq!(probe::frames(&ok).unwrap(), (Some(&b"abc"[..]), Some("grpc-status: 0\r\n".to_string())));
        assert_eq!(probe::frames(&frame(0, b"abc")).unwrap(), (Some(&b"abc"[..]), None));
        assert!(probe::frames(&ok[..ok.len() - 2]).is_err());
        assert!(probe::frames(&[frame(1, b"abc"), frame(0x80, b"grpc-status: 0")].concat()).is_err());
        assert!(probe::frames(&[frame(0, b"a"), frame(0, b"b")].concat()).is_err());

        let m = pb::Meta {
            valid_to: "2026-12-12".into(),
            counts: Some(pb::Counts { trips: 5, ..Default::default() }),
            realtime: Some(pb::RealtimeMeta { enabled: true, error: Some("a\nb".into()), ..Default::default() }),
            features: vec!["match".into(), "walks-abroad".into()],
            ..Default::default()
        };
        let lines = probe::meta_lines(&m);
        let get = |k: &str| lines.iter().find(|l| l.0 == k).map(|l| l.1.clone()).unwrap();
        assert_eq!((get("valid_to"), get("trips"), get("realtime_enabled"), get("realtime_error")), ("2026-12-12".into(), "5".into(), "1".into(), "a b".into()));
        assert_eq!(get("features"), "match,walks-abroad");
    }

    #[test]
    fn warm_settings_and_station_start() {
        use kante_core::geo::LatLon;
        use kante_core::*;
        let opt = warm::app_options();
        let p = plan::profile_from(&opt);
        assert!((p.speed_mps - 1.306).abs() < 1e-6 && p.escalators && !p.wheelchair && !p.is_step_free());
        let reach = plan::longest_walk(&opt);
        assert_eq!((reach, plan::far_reach(false, &p, reach, reach)), (1200, 2400));

        let pos = LatLon::from_deg(46.949_076_5, 7.439_123_4);
        let tt = Timetable {
            strings: [""].into_iter().collect(),
            stations: vec![Station { gtfs_id: "st".into(), name: "Bern".into(), pos, didok: 0, stops: vec![], weight: 1, modes: 0 }],
            stop_pattern_off: vec![0].into(),
            ..Timetable::default()
        };
        let app = state::App::bare(tt);
        let found = app.station_place(0);
        let from: wire::PlaceRef = pb::PlaceRef { pos: found.pos, ..Default::default() }.into();
        let asked = app.resolve(&from).unwrap();
        let warmed = warm::start_at(&app, 0).unwrap();
        assert_eq!((warmed.pos, warmed.station, &warmed.place.name), (asked.pos, asked.station, &asked.place.name));
        assert!(warmed.pos == pos && warmed.station.is_none());
    }
}
