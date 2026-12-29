//! `kante` — data build pipeline, probe CLI, and HTTP/gRPC-Web server.

mod build;
mod grpc;
mod limits;
mod live;
mod state;

pub use build::manifest;
pub use kante_answer::{moment, pb, wire};
pub use live::occupancy;

use anyhow::{Context, Result};
pub use kante_core::util::Args;
use std::path::PathBuf;
use std::sync::Arc;
use std::time::{Duration, Instant};

pub fn data_dir(args: &Args) -> PathBuf {
    args.get("data")
        .map(PathBuf::from)
        .or_else(|| std::env::var_os("KANTE_DATA").map(PathBuf::from))
        .unwrap_or_else(|| PathBuf::from("data"))
}

const USAGE: &str = concat!(
    "usage:\n",
    "  kante build [--data DIR] [--walk-bbox S,W,N,E] [--only timetable,osm,walkindex,links,shapes,search] [--force]\n",
    "  kante serve [--data DIR] [--port 8080] [--bind 0.0.0.0] [--app DIR]\n",
    "  kante probe [--url http://127.0.0.1:8080] --meta | --search QUERY\n",
    "  kante features [--data DIR]",
);

fn main() -> Result<()> {
    let raw: Vec<String> = std::env::args().skip(1).collect();
    let (cmd, rest) = raw.split_first().map_or(("help", &[][..]), |(c, r)| (c.as_str(), r));
    let args = Args::parse(rest)?;
    match cmd {
        "build" => build::run(&args),
        "serve" => serve(&args),
        "probe" => probe::run(&args),
        "features" => features(&args),
        _ => {
            eprintln!("{USAGE}");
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

pub(crate) fn app_router(app: Arc<state::App>, app_dir: Option<&std::path::Path>) -> axum::Router {
    use tower_http::{compression::CompressionLayer, services::ServeDir};
    let limits = limits::Limits::default();
    let grpc_routes = tonic::service::Routes::new(grpc::service(app))
        .into_axum_router()
        .layer(axum::middleware::from_fn_with_state(limits.clone(), limits::questions))
        .layer(tonic_web::GrpcWebLayer::new());
    let mut router = axum::Router::new()
        .route("/health", axum::routing::get(|| async { "ok" }))
        .layer(axum::middleware::from_fn_with_state(limits, limits::pages))
        .merge(grpc_routes);
    if let Some(dir) = app_dir {
        let index = dir.join("index.html");
        if index.exists() {
            let missing = move |uri: axum::http::Uri| {
                let index = index.clone();
                async move { app_fallback(uri.path(), &index) }
            };
            router = router.fallback_service(
                ServeDir::new(dir).fallback(axum::handler::HandlerWithoutStateExt::into_service(missing)),
            );
        } else {
            eprintln!("note: {} has no index.html; serving the API only", dir.display());
            router = router.fallback(|| async { axum::http::StatusCode::NOT_FOUND });
        }
    } else {
        router = router.fallback(|| async { axum::http::StatusCode::NOT_FOUND });
    }
    let cors = tower_http::cors::CorsLayer::permissive().max_age(Duration::from_secs(86_400));
    router
        .layer(axum::middleware::from_fn(server_timing))
        .layer(CompressionLayer::new().compress_when(Compressible))
        .layer(cors)
}

fn serve(args: &Args) -> Result<()> {
    let data = data_dir(args);
    let app = Arc::new(state::App::load(&data)?);
    live::start(app.clone());
    occupancy::start(app.clone());
    warm::start(app.clone());
    std::thread::spawn(|| loop {
        std::thread::sleep(Duration::from_secs(10));
        if kante_core::pool::trim(Duration::from_secs(60)) > 0 {
            kante_core::pool::released();
        }
    });

    let port: u16 = args.get("port").map(str::parse).transpose().context("--port")?.unwrap_or(8080);
    let bind = args.get("bind").unwrap_or("0.0.0.0").to_string();
    let app_dir = PathBuf::from(args.get("app").unwrap_or("app/dist"));

    let rt = tokio::runtime::Builder::new_multi_thread().enable_all().build()?;
    rt.block_on(async move {
        let stopping = app.shutdown.clone();
        let router = app_router(app, Some(&app_dir));
        let listener = tokio::net::TcpListener::bind((bind.as_str(), port))
            .await
            .with_context(|| format!("bind {bind}:{port}"))?;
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

#[derive(Clone, Copy)]
struct Compressible;
impl tower_http::compression::Predicate for Compressible {
    fn should_compress<B: axum::body::HttpBody>(&self, res: &axum::http::Response<B>) -> bool {
        let header = |name: &str| res.headers().get(name).and_then(|v| v.to_str().ok()).unwrap_or("");
        if header("content-type").starts_with("application/grpc-web") {
            return true;
        }
        tower_http::compression::predicate::DefaultPredicate::new().should_compress(res)
    }
}

fn app_fallback(path: &str, index: &std::path::Path) -> axum::response::Response {
    use axum::{
        http::{header, StatusCode},
        response::IntoResponse,
    };
    match is_page_address(path).then(|| std::fs::read(index).ok()).flatten() {
        Some(html) => ([(header::CONTENT_TYPE, "text/html; charset=utf-8"), (header::CACHE_CONTROL, "no-cache")], html)
            .into_response(),
        None => StatusCode::NOT_FOUND.into_response(),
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
            for (k, v) in meta_lines(&call(&url, "GetMeta", &pb::MetaRequest {}, 5)?) {
                println!("{k}={v}");
            }
        } else if let Some(q) = args.get("search") {
            let r: pb::SearchResponse =
                call(&url, "Search", &pb::SearchRequest { q: q.to_string(), ..Default::default() }, 10)?;
            println!("results={}", r.results.len());
        } else {
            bail!("kante probe [--url URL] --meta | --search QUERY");
        }
        Ok(())
    }

    pub(super) fn meta_lines(m: &pb::Meta) -> Vec<(&'static str, String)> {
        let (c, r) = (m.counts.unwrap_or_default(), m.realtime.clone().unwrap_or_default());
        vec![
            ("valid_from", m.valid_from.clone()),
            ("valid_to", m.valid_to.clone()),
            ("stations", c.stations.to_string()),
            ("trips", c.trips.to_string()),
            ("realtime_enabled", u8::from(r.enabled).to_string()),
            ("realtime_trips", r.trips.unwrap_or(0).to_string()),
            ("realtime_updated_at", r.updated_at.map(|t| t.to_string()).unwrap_or_default()),
            ("realtime_error", r.error.as_deref().unwrap_or("").replace(['\n', '\r'], " ")),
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
        let agent: ureq::Agent = ureq::Agent::config_builder()
            .http_status_as_error(false)
            .timeout_global(Some(Duration::from_secs(timeout_s)))
            .build()
            .into();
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
            Some("0") => R::decode(answer.context("an answer without a message")?)
                .context("an answer that is not the message asked for"),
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
    use crate::state::App;
    use kante_answer::{
        plan::{far_reach, longest_walk, profile_from},
        state::Endpoint,
        wire,
    };
    use kante_core::StationIdx;
    use std::sync::Arc;
    use std::time::{Duration, Instant};

    const STATIONS: usize = 40;
    const MOST: usize = 500;
    const EVERY: Duration = Duration::from_secs(10 * 60);

    pub(super) fn app_options() -> wire::PlanOptions {
        wire::PlanOptions { walk_speed: 1.306, ..Default::default() }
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

    pub fn warm(app: &App, stations: &[StationIdx]) -> usize {
        let opt = app_options();
        let (profile, reach) = (profile_from(&opt), longest_walk(&opt));
        let (far, mut n) = (far_reach(false, &profile, reach, reach), 0);
        for &st in stations {
            let (station, point) = (app.station_end(st), start_at(app, st));
            for (ep, to_here) in [(Some(&station), true), (Some(&station), false), (point.as_ref(), false)] {
                let Some(ep) = ep else { continue };
                let Some(_slot) = slot(app) else { return n };
                n += app.warm_pair(ep, &profile, reach, far, to_here);
            }
        }
        n
    }

    pub fn start(app: Arc<App>) {
        let n = std::env::var("KANTE_WARM_STATIONS").ok().map_or(STATIONS, |v| {
            v.trim().parse().unwrap_or_else(|_| {
                eprintln!("warm: KANTE_WARM_STATIONS={v:?} is not a number; {STATIONS} stations");
                STATIONS
            })
        });
        let n = n.min(MOST);
        if n == 0 || app.walk.is_none() {
            return;
        }
        let stations = busiest(&app, n);
        if let Err(e) = std::thread::Builder::new().name("warm".into()).spawn(move || loop {
            let t0 = Instant::now();
            let searched = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| warm(&app, &stations)))
                .unwrap_or_else(|_| {
                    eprintln!("warm: a search panicked; again in {} minutes", EVERY.as_secs() / 60);
                    0
                });
            if searched > 0 {
                eprintln!(
                    "warm: {searched} stop searches of {} stations in {:.1} s",
                    stations.len(),
                    t0.elapsed().as_secs_f64()
                );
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
    async fn health_and_server_timing() {
        use tower::ServiceExt;
        let app = Arc::new(state::App::bare(kante_core::Timetable::default()));
        let router = app_router(app, None);
        let res = router
            .oneshot(axum::http::Request::builder().uri("/health").body(axum::body::Body::empty()).unwrap())
            .await
            .unwrap();
        assert_eq!(res.status(), axum::http::StatusCode::OK);
        let st = res.headers().get("server-timing").unwrap().to_str().unwrap();
        assert!(st.starts_with("engine;dur=") && res.headers().get("timing-allow-origin").unwrap() == "*");
    }

    #[test]
    fn page_addresses_fall_back_files_do_not() {
        for page in ["/", "/journey", "/Santiago-de-Claude/", "/settings"] {
            assert!(is_page_address(page), "{page}");
        }
        for file in ["/main-AB12.js", "/chunks/app-3F2A.js", "/pricing.css"] {
            assert!(!is_page_address(file), "{file}");
        }
    }

    #[test]
    fn probe_frames_and_meta() {
        let frame = |flag: u8, b: &[u8]| [vec![flag], (b.len() as u32).to_be_bytes().to_vec(), b.to_vec()].concat();
        let ok = [frame(0, b"abc"), frame(0x80, b"grpc-status: 0\r\n")].concat();
        assert_eq!(probe::frames(&ok).unwrap(), (Some(&b"abc"[..]), Some("grpc-status: 0\r\n".into())));
        assert_eq!(probe::frames(&frame(0, b"abc")).unwrap(), (Some(&b"abc"[..]), None));
        for bad in [
            &ok[..ok.len() - 2],
            &[frame(1, b"abc"), frame(0x80, b"grpc-status: 0")].concat(),
            &[frame(0, b"a"), frame(0, b"b")].concat(),
        ] {
            assert!(probe::frames(bad).is_err());
        }
        let m = pb::Meta {
            valid_to: "2026-12-12".into(),
            counts: Some(pb::Counts { trips: 5, ..Default::default() }),
            realtime: Some(pb::RealtimeMeta { enabled: true, error: Some("a\nb".into()), ..Default::default() }),
            features: vec!["choose".into(), "walks-abroad".into()],
            ..Default::default()
        };
        let lines = probe::meta_lines(&m);
        let get = |k: &str| lines.iter().find(|l| l.0 == k).map(|l| l.1.clone()).unwrap();
        assert_eq!(
            (get("valid_to"), get("trips"), get("realtime_enabled"), get("realtime_error"), get("features")),
            ("2026-12-12".into(), "5".into(), "1".into(), "a b".into(), "choose,walks-abroad".into())
        );
    }

    #[test]
    fn warm_settings_and_station_start() {
        use kante_core::{geo::LatLon, *};
        let opt = warm::app_options();
        let (p, reach) = (kante_answer::plan::profile_from(&opt), kante_answer::plan::longest_walk(&opt));
        assert!((p.speed_mps - 1.306).abs() < 1e-6 && p.escalators && !p.wheelchair && !p.is_step_free());
        assert_eq!((reach, kante_answer::plan::far_reach(false, &p, reach, reach)), (1200, 2400));

        let pos = LatLon::from_deg(46.949_076_5, 7.439_123_4);
        let tt = Timetable {
            strings: [""].into_iter().collect(),
            stations: vec![Station {
                gtfs_id: "st".into(),
                name: "Bern".into(),
                pos,
                didok: 0,
                stops: vec![],
                weight: 1,
                modes: 0,
            }],
            stop_pattern_off: vec![0].into(),
            ..Timetable::default()
        };
        let app = state::App::bare(tt);
        let from: wire::PlaceRef = pb::PlaceRef { pos: app.station_place(0).pos, ..Default::default() }.into();
        let (asked, warmed) = (app.resolve(&from).unwrap(), warm::start_at(&app, 0).unwrap());
        assert_eq!((warmed.pos, warmed.station, &warmed.place.name), (asked.pos, asked.station, &asked.place.name));
        assert!(warmed.pos == pos && warmed.station.is_none());
    }
}
