//! `kante` — data build pipeline, probe CLI, and HTTP/gRPC server.

mod build;
mod grpc;
mod live;
mod liveapi;
mod overlay;
mod state;

pub use build::{clip, manifest};
pub use kante_answer::{moment, pb, wire};
pub use live::{occupancy, profiles};
pub use liveapi::formation;

use anyhow::{bail, Context, Result};
pub use kante_core::util::Args;
use std::path::PathBuf;
use std::sync::Arc;
use std::time::{Duration, Instant};

#[global_allocator]
static ALLOC: kante_core::mem::CountingAlloc = kante_core::mem::CountingAlloc;

pub fn data_dir(args: &Args) -> PathBuf {
    args.get("data")
        .map(PathBuf::from)
        .or_else(|| std::env::var_os("KANTE_DATA").map(PathBuf::from))
        .unwrap_or_else(|| PathBuf::from("data"))
}

const USAGE: &str = concat!(
    "usage:\n",
    "  kante build [--data DIR] [--walk-bbox S,W,N,E] [--only timetable,osm,doors,elevation,links,shapes,search] [--force] [--without-register]\n",
    "  kante serve [--data DIR] [--port 8080] [--bind 0.0.0.0] [--app DIR] [--shares DIR] [--share-app URL]\n",
    "  kante probe [--url http://127.0.0.1:8080] --meta | --search QUERY\n",
    "  kante features [--data DIR]\n",
    "  kante client --out DIR [--data DIR]\n",
    "  kante wikidata-wanted [--data DIR] [--pbf FILE]",
);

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
        "client" => client(&args),
        "wikidata-wanted" => wikidata_wanted(&args),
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

/// The files with which a browser answers by itself.
fn client(args: &Args) -> Result<()> {
    let (data, out) = (data_dir(args), PathBuf::from(args.get("out").context("--out DIR")?));
    let app = state::App::load(&data)?;
    let links = kante_core::io::load::<kante_core::LinkData>(&data.join("built/links.bin"), kante_core::LINKS_SCHEMA)?;
    let index = kante_search::load(&data.join("built/search.bin"))?;
    let mut stamp = kante_core::util::Fnv(0xcbf2_9ce4_8422_2325);
    stamp.bytes(&std::fs::read(data.join("built/search.bin"))?);
    if app.links.is_none() || app.search.is_none() || app.doors.is_none() || app.shapes.is_none() {
        bail!("not all of the data is there");
    }
    kante_client::pack::pack(&app, &links, Some(&index), stamp.0, &out)
}

fn wikidata_wanted(args: &Args) -> Result<()> {
    use std::io::Write;
    let pbfs =
        args.get("pbf").map(|p| vec![PathBuf::from(p)]).unwrap_or_else(|| build::extracts(&data_dir(args), false));
    if pbfs.is_empty() || pbfs.iter().any(|p| !p.exists()) {
        bail!(
            "no OpenStreetMap extract ({})",
            pbfs.iter().map(|p| p.display().to_string()).collect::<Vec<_>>().join(", ")
        );
    }
    let qids = kante_search::wikidata_wanted(&pbfs, &mut |l| eprintln!("  {l}"))?;
    eprintln!("{} Wikidata items", qids.len());
    let mut out = std::io::BufWriter::new(std::io::stdout().lock());
    for q in qids {
        writeln!(out, "{q}")?;
    }
    Ok(out.flush()?)
}

fn serve(args: &Args) -> Result<()> {
    let data = data_dir(args);
    let app = Arc::new(state::App::load(&data)?);
    live::start(app.clone());
    profiles::start(app.clone());
    occupancy::start(app.clone());
    warm::start(app.clone());
    std::thread::spawn(|| loop {
        std::thread::sleep(Duration::from_secs(10));
        if kante_core::pool::trim(Duration::from_secs(60)) > 0 {
            kante_core::pool::released();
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
    let share_app = args
        .get("share-app")
        .map(str::to_string)
        .or_else(|| std::env::var("KANTE_SHARE_APP").ok())
        .unwrap_or_else(|| shares::DEFAULT_APP.to_string());
    let shares = shares::Shares::open(shares_dir, share_app);

    let rt = tokio::runtime::Builder::new_multi_thread().enable_all().build()?;
    rt.block_on(async move {
        use tower_http::{compression::CompressionLayer, services::ServeDir};
        let stopping = app.shutdown.clone();
        let grpc_routes = tonic::service::Routes::new(grpc::service(app.clone(), shares.clone()))
            .into_axum_router()
            .layer(tonic_web::GrpcWebLayer::new());
        let mut router = shares::routes(shares)
            .merge(overlay::routes(app.clone(), &data.join("client")))
            .merge(grpc_routes)
            .merge(gone_json_api());
        let index = app_dir.join("index.html");
        if index.exists() {
            let missing = move |uri: axum::http::Uri| {
                let index = index.clone();
                async move { app_fallback(uri.path(), &index) }
            };
            router = router.fallback_service(
                ServeDir::new(&app_dir).fallback(axum::handler::HandlerWithoutStateExt::into_service(missing)),
            );
        } else {
            eprintln!(
                "note: {} has no index.html; serving the API only (build the app with `npm run build` in app/)",
                app_dir.display()
            );
            router = router.fallback(|| async { axum::http::StatusCode::NOT_FOUND });
        }
        let cors = tower_http::cors::CorsLayer::permissive().max_age(Duration::from_secs(86_400));
        let router = router
            .layer(axum::middleware::from_fn(server_timing))
            .layer(CompressionLayer::new().compress_when(Compressible))
            .layer(cors);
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

fn gone_json_api() -> axum::Router {
    let gone = || async {
        (
            axum::http::StatusCode::SERVICE_UNAVAILABLE,
            axum::Json(serde_json::json!({ "error": "this server no longer has the JSON API: reload the app" })),
        )
    };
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
        // (the browser's files are gzip already)
        if header("content-type") == overlay::PACKED {
            return false;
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
            ("doors", c.doors.to_string()),
            ("register_doors", c.register_doors.to_string()),
            ("sloped_edges", c.sloped_edges.to_string()),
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
        moment::Moment,
        plan::{far_reach, longest_walk, profile_from},
        state::Endpoint,
        wire,
    };
    use kante_core::{StationIdx, WalkProfile};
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

    pub fn warm(app: &App, stations: &[StationIdx], at: Moment) -> usize {
        let opt = app_options();
        let (profile, reach) = (WalkProfile { at: Some(at.walk_time()), ..profile_from(&opt) }, longest_walk(&opt));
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
            let searched =
                std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| warm(&app, &stations, Moment::now())))
                    .unwrap_or_else(|_| {
                        eprintln!("warm: a search panicked; again in {} minutes", EVERY.as_secs() / 60);
                        0
                    });
            if searched > 0 {
                let (kept, bytes) = app.reaches.lock().warm_size();
                eprintln!(
                    "warm: {searched} stop searches of {} stations in {:.1} s ({kept} kept, about {} kB)",
                    stations.len(),
                    t0.elapsed().as_secs_f64(),
                    bytes / 1024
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
    async fn every_answer_says_how_long_the_server_took() {
        use tower::ServiceExt;
        let slow = || async {
            tokio::time::sleep(Duration::from_millis(20)).await;
            "ok"
        };
        let app = axum::Router::new()
            .route("/slow", axum::routing::get(slow))
            .layer(axum::middleware::from_fn(server_timing));
        let res = app
            .oneshot(axum::http::Request::builder().uri("/slow").body(axum::body::Body::empty()).unwrap())
            .await
            .unwrap();
        let st = res.headers().get("server-timing").unwrap().to_str().unwrap();
        let ms: f64 = st.strip_prefix("engine;dur=").unwrap().parse().unwrap();
        assert!((20.0..2000.0).contains(&ms) && res.headers().get("timing-allow-origin").unwrap() == "*", "{st}");
    }

    #[tokio::test]
    async fn the_json_api_is_unavailable_not_missing() {
        use tower::ServiceExt;
        for (method, path) in
            [("GET", "/api/meta"), ("POST", "/api/plan"), ("GET", "/api/search?q=bern"), ("GET", "/api")]
        {
            let req = axum::http::Request::builder().method(method).uri(path).body(axum::body::Body::empty()).unwrap();
            assert_eq!(
                gone_json_api().oneshot(req).await.unwrap().status(),
                axum::http::StatusCode::SERVICE_UNAVAILABLE,
                "{method} {path}"
            );
        }
    }

    #[test]
    fn page_addresses_fall_back_files_do_not() {
        for page in ["/", "/journey", "/Santiago-de-Claude/", "/settings/addons"] {
            assert!(is_page_address(page), "{page}");
        }
        for file in ["/main-AB12.js", "/chunks/ar-3F2A.js", "/map-places/index.json", "/bern-events.js", "/pricing.css"]
        {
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
        assert_eq!((read("{}").unwrap(), read(&format!("{{\"t\":{now}}}")).unwrap()), (None, Some(now)));
        assert!(read("{\"t\":99999999999999}").unwrap_err().to_string().contains("time out of range"));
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
            features: vec!["match".into(), "walks-abroad".into()],
            ..Default::default()
        };
        let lines = probe::meta_lines(&m);
        let get = |k: &str| lines.iter().find(|l| l.0 == k).map(|l| l.1.clone()).unwrap();
        assert_eq!(
            (get("valid_to"), get("trips"), get("realtime_enabled"), get("realtime_error")),
            ("2026-12-12".into(), "5".into(), "1".into(), "a b".into())
        );
        assert_eq!(get("features"), "match,walks-abroad");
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

// ------------------------------------------------------------------ shared journeys

pub mod shares {
    use axum::extract::{Path, State};
    use axum::http::{header, HeaderMap, StatusCode};
    use axum::response::{Html, IntoResponse, Response};
    use axum::{routing::get, Router};
    use parking_lot::Mutex;
    use rustc_hash::FxHashMap;
    use serde::{Deserialize, Serialize};
    use std::path::PathBuf;
    use std::sync::{
        atomic::{AtomicUsize, Ordering},
        Arc,
    };

    pub const DEFAULT_APP: &str = "https://justmycode37.github.io/Santiago-de-Claude/";
    const ID_LEN: usize = 10;
    const ALPHABET: &[u8; 62] = b"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";
    const MAX_KEPT: usize = 200_000;
    const KEEP_DAYS: u64 = 400;
    const PER_CLIENT_HOUR: usize = 60;
    const ALL_HOUR: usize = 1_000;

    #[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
    #[serde(deny_unknown_fields, rename_all = "camelCase")]
    pub struct End {
        pub title: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        pub subtitle: Option<String>,
        pub lng_lat: [f64; 2],
        #[serde(default, skip_serializing_if = "Option::is_none")]
        pub kante_id: Option<String>,
    }

    #[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
    #[serde(deny_unknown_fields)]
    pub struct Shared {
        pub from: End,
        pub to: End,
        pub mode: String,
        pub at: i64,
        pub rides: String,
        #[serde(default)]
        pub description: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        pub options: Option<serde_json::Map<String, serde_json::Value>>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        pub core: Option<String>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        pub via: Option<End>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        pub via_stay_s: Option<u32>,
    }

    fn text_ok(s: &str, max: usize, lines: bool) -> bool {
        s.chars().count() <= max && s.chars().all(|c| !c.is_control() || (lines && c == '\n'))
    }
    fn end_ok(e: &End) -> bool {
        let [lng, lat] = e.lng_lat;
        !e.title.trim().is_empty()
            && text_ok(&e.title, 200, false)
            && e.subtitle.as_deref().is_none_or(|s| text_ok(s, 200, false))
            && e.kante_id.as_deref().is_none_or(|s| text_ok(s, 120, false))
            && lng.is_finite()
            && lat.is_finite()
            && lng.abs() <= 180.0
            && lat.abs() <= 90.0
    }
    pub fn valid(s: &Shared, now: i64) -> bool {
        end_ok(&s.from)
            && end_ok(&s.to)
            && matches!(s.mode.as_str(), "dep" | "arr")
            && s.at.checked_sub(now).is_some_and(|d| d.unsigned_abs() <= 400 * 86_400)
            && rides_ok(&s.rides)
            && s.core.as_deref().is_none_or(|c| !c.is_empty() && rides_ok(c))
            && text_ok(&s.description, 4_000, true)
            && s.options.as_ref().is_none_or(|o| serde_json::to_string(o).is_ok_and(|j| j.len() <= 2_000))
            && s.via.as_ref().is_none_or(end_ok)
            && s.via_stay_s.is_none_or(|t| s.via.is_some() && t <= kante_answer::plan::MAX_VIA_STAY_S)
    }
    fn rides_ok(rides: &str) -> bool {
        rides.len() <= 2_000
            && !rides.chars().any(char::is_control)
            && rides.split(' ').filter(|r| !r.is_empty()).all(|r| {
                let p: Vec<&str> = r.split('|').collect();
                p.len() == 4
                    && !p[0].is_empty()
                    && !p[1].is_empty()
                    && p[2].parse::<u32>().is_ok()
                    && p[3].parse::<u32>().is_ok()
            })
    }
    pub fn valid_id(id: &str) -> bool {
        id.len() == ID_LEN && id.bytes().all(|b| b.is_ascii_alphanumeric())
    }

    fn new_id() -> std::io::Result<String> {
        let (mut id, mut buf) = (String::with_capacity(ID_LEN), [0u8; 32]);
        while id.len() < ID_LEN {
            getrandom::getrandom(&mut buf).map_err(|e| std::io::Error::other(e.to_string()))?;
            id.extend(
                buf.iter().filter(|&&b| b < 248).map(|&b| ALPHABET[(b % 62) as usize] as char).take(ID_LEN - id.len()),
            );
        }
        Ok(id)
    }

    pub struct Shares {
        dir: PathBuf,
        app: String,
        kept: AtomicUsize,
        writes: Mutex<FxHashMap<String, Vec<i64>>>,
        seen: Mutex<FxHashMap<u64, String>>,
    }

    impl Shares {
        fn new(dir: PathBuf, app: String) -> Shares {
            Shares { dir, app, kept: AtomicUsize::new(0), writes: Default::default(), seen: Default::default() }
        }
        pub fn open(dir: PathBuf, app: String) -> Arc<Shares> {
            let shares = Arc::new(Shares::new(dir, app));
            let s = Arc::downgrade(&shares);
            std::thread::spawn(move || {
                while let Some(s) = s.upgrade() {
                    s.kept.store(s.sweep(std::time::Duration::from_secs(KEEP_DAYS * 86_400)), Ordering::Relaxed);
                    drop(s);
                    std::thread::sleep(std::time::Duration::from_secs(86_400));
                }
            });
            shares
        }
        fn key(json: &[u8]) -> u64 {
            use std::hash::BuildHasher;
            static KEYS: std::sync::OnceLock<std::collections::hash_map::RandomState> = std::sync::OnceLock::new();
            KEYS.get_or_init(std::collections::hash_map::RandomState::new).hash_one(json)
        }
        pub fn known(&self, s: &Shared) -> Option<String> {
            let id = self.seen.lock().get(&Shares::key(&serde_json::to_vec(s).ok()?))?.clone();
            (self.load(&id).as_ref() == Some(s)).then_some(id)
        }
        fn path(&self, id: &str) -> PathBuf {
            self.dir.join(&id[..2]).join(format!("{id}.json"))
        }
        fn sweep(&self, age: std::time::Duration) -> usize {
            let Ok(shards) = std::fs::read_dir(&self.dir) else { return 0 };
            let mut left = 0;
            for f in shards.flatten().filter_map(|s| std::fs::read_dir(s.path()).ok()).flatten().flatten() {
                if f.metadata().and_then(|m| m.modified()).ok().and_then(|t| t.elapsed().ok()).is_some_and(|e| e > age)
                {
                    let _ = std::fs::remove_file(f.path());
                } else {
                    left += 1;
                }
            }
            left
        }
        fn allow(&self, client: &str, now: i64) -> bool {
            let mut w = self.writes.lock();
            w.retain(|_, times| {
                times.retain(|&t| now - t < 3_600);
                !times.is_empty()
            });
            if w.get("").map_or(0, Vec::len) >= ALL_HOUR || w.get(client).map_or(0, Vec::len) >= PER_CLIENT_HOUR {
                return false;
            }
            w.entry(String::new()).or_default().push(now);
            w.entry(client.to_string()).or_default().push(now);
            true
        }
        pub fn save(&self, s: &Shared) -> std::io::Result<String> {
            let json = serde_json::to_vec(s).map_err(std::io::Error::other)?;
            for _ in 0..8 {
                let id = new_id()?;
                let path = self.path(&id);
                if path.exists() {
                    continue;
                }
                std::fs::create_dir_all(path.parent().unwrap())?;
                let part = path.with_extension("part");
                std::fs::write(&part, &json)?;
                std::fs::rename(&part, &path)?;
                self.kept.fetch_add(1, Ordering::Relaxed);
                self.seen.lock().insert(Shares::key(&json), id.clone());
                return Ok(id);
            }
            Err(std::io::Error::other("no free id"))
        }
        pub fn load(&self, id: &str) -> Option<Shared> {
            valid_id(id).then(|| serde_json::from_slice(&std::fs::read(self.path(id)).ok()?).ok()).flatten()
        }
    }

    pub fn routes(shares: Arc<Shares>) -> Router {
        Router::new().route("/s/{id}", get(page)).with_state(shares)
    }
    pub fn client(headers: &HeaderMap) -> String {
        headers
            .get("cf-connecting-ip")
            .and_then(|v| v.to_str().ok())
            .filter(|v| !v.trim().is_empty())
            .unwrap_or("-")
            .chars()
            .take(64)
            .collect()
    }
    pub fn app_of(shares: &Shares) -> &str {
        &shares.app
    }

    pub async fn keep(
        shares: &Arc<Shares>,
        mut s: Shared,
        client: &str,
    ) -> Result<(String, bool), (StatusCode, &'static str)> {
        let now = crate::moment::now_unix();
        for e in [&mut s.from, &mut s.to] {
            e.lng_lat = e.lng_lat.map(|v| (v * 1e7).round() / 1e7);
        }
        if !valid(&s, now) {
            return Err((StatusCode::BAD_REQUEST, "not a journey"));
        }
        let (sh, again) = (shares.clone(), s.clone());
        if let Ok(Some(id)) = tokio::task::spawn_blocking(move || sh.known(&again)).await {
            return Ok((id, false));
        }
        if shares.kept.load(Ordering::Relaxed) >= MAX_KEPT {
            return Err((StatusCode::INSUFFICIENT_STORAGE, "no room for more shared journeys"));
        }
        if !shares.allow(client, now) {
            return Err((StatusCode::TOO_MANY_REQUESTS, "too many shared journeys; try again later"));
        }
        let sh = shares.clone();
        match tokio::task::spawn_blocking(move || sh.save(&s)).await {
            Ok(Ok(id)) => Ok((id, true)),
            _ => Err((StatusCode::INTERNAL_SERVER_ERROR, "could not keep the journey")),
        }
    }
    pub async fn fetch(shares: &Arc<Shares>, id: String) -> Option<Shared> {
        let sh = shares.clone();
        tokio::task::spawn_blocking(move || sh.load(&id)).await.ok().flatten()
    }
    pub fn escape(s: &str) -> String {
        let mut out = String::with_capacity(s.len());
        for c in s.chars() {
            match c {
                '&' => out.push_str("&amp;"),
                '<' => out.push_str("&lt;"),
                '>' => out.push_str("&gt;"),
                '"' => out.push_str("&quot;"),
                '\'' => out.push_str("&#39;"),
                _ => out.push(c),
            }
        }
        out
    }
    pub fn page_html(app: &str, id: &str, s: Option<&Shared>) -> String {
        let (title, desc) = match s {
            Some(s) => (
                format!("{} → {}", s.from.title, s.to.title),
                s.description
                    .lines()
                    .next()
                    .filter(|l| !l.trim().is_empty())
                    .unwrap_or("A journey by public transport")
                    .to_string(),
            ),
            None => ("Shared journey not found".into(), "This shared journey is not kept any more.".into()),
        };
        let to = if s.is_some() { format!("{app}#s={id}") } else { app.to_string() };
        let (title, desc, to) = (escape(&title), escape(&desc), escape(&to));
        let to_js = serde_json::to_string(&format!("{app}#s={id}")).unwrap_or_default().replace('<', "\\u003c");
        let go = s.map_or_else(String::new, |_| {
            format!("<meta http-equiv=\"refresh\" content=\"0; url={to}\"><script>location.replace({to_js})</script>")
        });
        format!(
            "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\">\
<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">\
<title>{title}</title><meta property=\"og:type\" content=\"website\"><meta property=\"og:title\" content=\"{title}\">\
<meta property=\"og:description\" content=\"{desc}\"><meta name=\"description\" content=\"{desc}\">{go}</head>\
<body style=\"font:16px system-ui,sans-serif;margin:2rem\"><p><strong>{title}</strong><br>{desc}</p>\
<p><a href=\"{to}\">Open in the journey planner</a></p></body></html>"
        )
    }
    async fn page(State(shares): State<Arc<Shares>>, Path(id): Path<String>) -> Response {
        let s = fetch(&shares, id.clone()).await;
        let (status, id) = (
            if s.is_some() { StatusCode::OK } else { StatusCode::NOT_FOUND },
            if valid_id(&id) { id } else { String::new() },
        );
        let headers = [
            (header::CACHE_CONTROL, "public, max-age=3600"),
            (header::HeaderName::from_static("x-robots-tag"), "noindex"),
            (header::REFERRER_POLICY, "no-referrer"),
        ];
        (status, headers, Html(page_html(&shares.app, &id, s.as_ref()))).into_response()
    }

    // to and from the wire

    use crate::pb;
    use kante_answer::wire::{coord, mode, mode_word, ts, HILLS, STAIRS};

    fn number(v: f32) -> serde_json::Value {
        if v.fract() == 0.0 && v.abs() < 1e9 {
            (v as i64).into()
        } else {
            v.to_string().parse::<f64>().map_or(serde_json::Value::Null, Into::into)
        }
    }

    fn options_json(o: &pb::PlanOptions) -> serde_json::Map<String, serde_json::Value> {
        let mut m = serde_json::Map::new();
        let mut put = |k: &str, v: Option<serde_json::Value>| {
            if let Some(v) = v {
                m.insert(k.to_string(), v);
            }
        };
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
        let modes = m
            .get("modes")
            .and_then(serde_json::Value::as_array)
            .into_iter()
            .flatten()
            .filter_map(|v| v.as_str())
            .map(|x| mode(x) as i32)
            .filter(|&x| x != 0)
            .collect();
        pb::PlanOptions {
            walk_speed: f("walkSpeed").map(|v| v as f32),
            stairs: STAIRS.iter().find(|x| x.1 == s("stairs")).map_or(pb::Stairs::Unspecified, |x| x.0) as i32,
            escalators: b("escalators"),
            wheelchair: b("wheelchair"),
            hills: HILLS.iter().find(|x| x.1 == s("hills")).map_or(pb::Hills::Unspecified, |x| x.0) as i32,
            flatter_changes: b("flatterChanges"),
            transfer_margin_s: f("transferMarginS").map(|v| v as i32),
            max_walk_min: f("maxWalkMin").map(|v| v as f32),
            modes,
            max_transfers: f("maxTransfers").map(|v| v.max(0.0) as u32),
        }
    }

    impl From<Shared> for pb::SharedJourney {
        fn from(s: Shared) -> Self {
            let end = |e: End| {
                Some(pb::ShareEnd {
                    title: e.title,
                    subtitle: e.subtitle,
                    pos: Some(coord(e.lng_lat)),
                    kante_id: e.kante_id,
                })
            };
            let mode = match s.mode.as_str() {
                "dep" => pb::TimeMode::Depart,
                "arr" => pb::TimeMode::Arrive,
                _ => pb::TimeMode::Unspecified,
            };
            pb::SharedJourney {
                from: end(s.from),
                to: end(s.to),
                mode: mode as i32,
                at: ts(s.at),
                rides: s.rides,
                description: s.description,
                options: s.options.as_ref().map(options_of),
                core: s.core,
                via: s.via.and_then(end),
                via_stay_s: s.via_stay_s.unwrap_or(0),
            }
        }
    }

    impl TryFrom<pb::SharedJourney> for Shared {
        type Error = String;
        fn try_from(s: pb::SharedJourney) -> Result<Self, String> {
            let end = |e: Option<pb::ShareEnd>, name: &str| -> Result<End, String> {
                let e = e.ok_or_else(|| format!("{name} is required"))?;
                let p = e.pos.ok_or_else(|| format!("{name}.pos is required"))?;
                Ok(End { title: e.title, subtitle: e.subtitle, lng_lat: [p.lon(), p.lat()], kante_id: e.kante_id })
            };
            let mode = match s.mode() {
                pb::TimeMode::Depart => "dep",
                pb::TimeMode::Arrive => "arr",
                pb::TimeMode::Unspecified => "",
            };
            Ok(Shared {
                from: end(s.from, "from")?,
                to: end(s.to, "to")?,
                mode: mode.into(),
                at: i64::from(s.at),
                rides: s.rides,
                description: s.description,
                options: s.options.as_ref().map(options_json),
                core: s.core,
                via: s.via.map(|v| end(Some(v), "via")).transpose()?,
                via_stay_s: (s.via_stay_s > 0).then_some(s.via_stay_s),
            })
        }
    }

    #[cfg(test)]
    mod tests {
        use super::*;
        use crate::moment::now_unix;

        fn trip(now: i64) -> Shared {
            Shared {
                from: End {
                    title: "Bern, Bahnhof".into(),
                    subtitle: None,
                    lng_lat: [7.439134, 46.948831],
                    kante_id: Some("st:8507000".into()),
                },
                to: End {
                    title: "Café <A&B> \"1\"".into(),
                    subtitle: Some("Zürich".into()),
                    lng_lat: [8.54021, 47.37806],
                    kante_id: None,
                },
                mode: "dep".into(),
                at: now + 3_600,
                rides: "1.TA.91-8-B-j26-1.1.H|2026-12-02|3|5 7|2026-12-03|1|2".into(),
                description: "12:00 – 13:00 · IC 8 → Tram 6\n12:00 Bern → 12:56 Zürich HB · IC 8".into(),
                options: serde_json::json!({ "walkSpeed": 1.2, "transferMarginS": 120, "modes": ["rail"] })
                    .as_object()
                    .cloned(),
                core: Some("7|2026-12-03|1|2".into()),
                via: None,
                via_stay_s: None,
            }
        }
        fn temp_dir(name: &str) -> PathBuf {
            let d = std::env::temp_dir().join(format!("kante-shares-{name}-{}", std::process::id()));
            let _ = std::fs::remove_dir_all(&d);
            d
        }

        #[test]
        fn roundtrip_validation_rate_limit_html_and_sweep() {
            let (now, s) = (now_unix(), trip(now_unix()));
            assert!(
                valid(&s, now) && valid(&Shared { rides: String::new(), description: String::new(), ..s.clone() }, now)
            );
            for b in [
                Shared { mode: "x".into(), ..s.clone() },
                Shared { at: now + 500 * 86_400, ..s.clone() },
                Shared { at: i64::MIN, ..s.clone() },
                Shared { at: i64::MAX, ..s.clone() },
                Shared { rides: "a|b|c".into(), ..s.clone() },
                Shared { rides: "a|b|1|x".into(), ..s.clone() },
                Shared { description: "x".repeat(4_001), ..s.clone() },
                Shared { description: "bell\u{7}".into(), ..s.clone() },
                Shared { from: End { title: " ".into(), ..s.from.clone() }, ..s.clone() },
                Shared { to: End { lng_lat: [200.0, 0.0], ..s.to.clone() }, ..s.clone() },
                Shared { to: End { title: "a\nb".into(), ..s.to.clone() }, ..s.clone() },
                Shared { options: serde_json::json!({ "x": "y".repeat(2_000) }).as_object().cloned(), ..s.clone() },
                Shared { core: Some(String::new()), ..s.clone() },
                Shared { core: Some("a|b|1".into()), ..s.clone() },
                Shared { via: Some(End { title: String::new(), ..s.from.clone() }), ..s.clone() },
                Shared { via: Some(s.from.clone()), via_stay_s: Some(12 * 3600 + 1), ..s.clone() },
                Shared { via: Some(End { lng_lat: [7.0, 91.0], ..s.from.clone() }), ..s.clone() },
                Shared { via_stay_s: Some(300), ..s.clone() },
            ] {
                assert!(!valid(&b, now), "{b:?}");
            }
            assert!(valid(&Shared { via: Some(s.from.clone()), via_stay_s: Some(12 * 3600), ..s.clone() }, now));
            for kante_id in [None, Some("addr:1".to_string())] {
                assert!(valid(&Shared { via: Some(End { kante_id, ..s.from.clone() }), ..s.clone() }, now));
            }
            let bad_json = r#"{"from":{"title":"A","lngLat":[1,2],"photo":"x"},"to":{"title":"B","lngLat":[1,2]},"mode":"dep","at":1,"rides":""}"#;
            assert!(serde_json::from_str::<Shared>(bad_json).is_err());

            let ids: std::collections::HashSet<String> = (0..1000).map(|_| new_id().unwrap()).collect();
            assert!(ids.len() == 1000 && ids.iter().all(|i| valid_id(i)));

            let dir = temp_dir("all");
            let shares = Shares::open(dir.clone(), DEFAULT_APP.into());
            let id = shares.save(&s).unwrap();
            assert!(valid_id(&id));
            assert_eq!((shares.load(&id), shares.known(&s)), (Some(s.clone()), Some(id.clone())));
            assert_eq!(
                (
                    shares.known(&Shared { description: "other".into(), ..s.clone() }),
                    shares.load("0000000000"),
                    shares.load("../../etc/x")
                ),
                (None, None, None)
            );
            let from_app: Shared = serde_json::from_str(concat!(
                r#"{"from":{"title":"A","lngLat":[7.4,46.9]},"to":{"title":"B","lngLat":[8.5,47.3],"kanteId":"st:1","subtitle":"x"},"#,
                r#""mode":"arr","at":1796248780,"rides":"","description":""}"#,
            )).unwrap();
            assert_eq!(
                (from_app.to.kante_id.as_deref(), from_app.via, from_app.via_stay_s),
                (Some("st:1"), None, None)
            );
            let olten = End {
                title: "Olten".into(),
                subtitle: None,
                lng_lat: [7.9078, 47.3518],
                kante_id: Some("st:8500218".into()),
            };
            let via = Shared { via: Some(olten), via_stay_s: Some(900), ..s.clone() };
            assert!(valid(&via, now_unix()));
            let vid = shares.save(&via).unwrap();
            assert_eq!(shares.load(&vid), Some(via));
            assert_eq!(
                (
                    shares.sweep(std::time::Duration::from_secs(3_600)),
                    shares.sweep(std::time::Duration::ZERO),
                    shares.load(&id)
                ),
                (2, 0, None)
            );

            let (lim, t) = (Shares::new(PathBuf::new(), DEFAULT_APP.into()), 1_000_000);
            for _ in 0..PER_CLIENT_HOUR {
                assert!(lim.allow("1.2.3.4", t));
            }
            assert!(!lim.allow("1.2.3.4", t + 10) && lim.allow("5.6.7.8", t + 10) && lim.allow("1.2.3.4", t + 3_600));

            let html = page_html(DEFAULT_APP, "Ab3dE6fG9h", Some(&s));
            for want in [
                "<title>Bern, Bahnhof → Café &lt;A&amp;B&gt; &quot;1&quot;</title>",
                "og:description\" content=\"12:00 – 13:00 · IC 8 → Tram 6\"",
                "url=https://justmycode37.github.io/Santiago-de-Claude/#s=Ab3dE6fG9h\"",
                "location.replace(\"https://justmycode37.github.io/Santiago-de-Claude/#s=Ab3dE6fG9h\")",
            ] {
                assert!(html.contains(want), "{want}");
            }
            assert!(!html.contains("<A&B>"));
            let gone = page_html(DEFAULT_APP, "Ab3dE6fG9h", None);
            assert!(gone.contains("not found") && !gone.contains("refresh") && !gone.contains("#s="));
            let _ = std::fs::remove_dir_all(dir);
        }

        #[tokio::test]
        async fn kept_journey_http_page_and_limits() {
            use http_body_util::BodyExt;
            use tower::ServiceExt;
            let dir = temp_dir("keep");
            let (shares, s) = (Shares::open(dir.clone(), "https://app.test/".into()), trip(now_unix()));
            let (id, new) = keep(&shares, s.clone(), "1.2.3.4").await.unwrap();
            assert!(new && valid_id(&id));
            assert_eq!(
                (
                    fetch(&shares, id.clone()).await,
                    fetch(&shares, "0000000000".into()).await,
                    fetch(&shares, "../../x".into()).await
                ),
                (Some(s.clone()), None, None)
            );

            let router = routes(shares.clone());
            let call = |path: &str| {
                let (r, req) =
                    (router.clone(), axum::http::Request::get(path).body(axum::body::Body::empty()).unwrap());
                async move {
                    let (parts, body) = r.oneshot(req).await.unwrap().into_parts();
                    (
                        parts.status,
                        parts.headers,
                        String::from_utf8(body.collect().await.unwrap().to_bytes().to_vec()).unwrap(),
                    )
                }
            };
            let (status, headers, body) = call(&format!("/s/{id}")).await;
            assert!(
                status == StatusCode::OK
                    && headers[header::CONTENT_TYPE].to_str().unwrap().starts_with("text/html")
                    && body.contains(&format!("https://app.test/#s={id}"))
            );
            let (status, _, body) = call("/s/nope").await;
            assert!(status == StatusCode::NOT_FOUND && !body.contains("#s="));

            assert_eq!(
                keep(&shares, Shared { mode: "x".into(), ..s.clone() }, "1.2.3.4").await.unwrap_err().0,
                StatusCode::BAD_REQUEST
            );
            for _ in 0..PER_CLIENT_HOUR + 5 {
                assert_eq!(keep(&shares, s.clone(), "9.9.9.9").await.unwrap(), (id.clone(), false));
            }
            for i in 0..PER_CLIENT_HOUR {
                assert!(keep(&shares, Shared { description: format!("{i}"), ..s.clone() }, "9.9.9.9").await.unwrap().1);
            }
            assert_eq!(
                keep(&shares, Shared { description: "more".into(), ..s.clone() }, "9.9.9.9").await.unwrap_err().0,
                StatusCode::TOO_MANY_REQUESTS
            );
            let _ = std::fs::remove_dir_all(dir);
        }
    }
}
