//! `kante` — data build pipeline, probe CLI, and HTTP/gRPC server.

mod build;
mod card;
mod grpc;
mod limits;
mod live;
mod liveapi;
mod overlay;
mod preview;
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
    "  kante serve [--data DIR] [--port 8080] [--bind 0.0.0.0] [--app DIR]\n",
    "  kante probe [--url http://127.0.0.1:8080] --meta\n",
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
    let app = state::App::serving(&data_dir(args))?;
    occupancy::load_now(&app);
    println!("features={}", grpc::live_metadata(&app).features.join(","));
    Ok(())
}

/// The files with which a browser answers by itself.
fn client(args: &Args) -> Result<()> {
    let (data, out) = (data_dir(args), PathBuf::from(args.get("out").context("--out DIR")?));
    let app = state::App::load(&data)?;
    let links = kante_core::io::load::<kante_core::LinkData>(&data.join("built/links.bin"), kante_core::LINKS_SCHEMA)?;
    let index = app.search.as_ref().and_then(|s| s.full_index()).context("missing full search index")?;
    // The national index is already resident. Fingerprint the file in bounded chunks.
    use std::io::Read;
    let mut file = std::fs::File::open(data.join("built/search.bin"))?;
    let mut block = vec![0; 256 * 1024];
    let mut stamp = kante_core::util::Fnv::new();
    loop {
        let n = file.read(&mut block)?;
        if n == 0 {
            break;
        }
        stamp.bytes(&block[..n]);
    }
    if app.links.is_none() || app.doors.is_none() || app.shapes.is_none() {
        bail!("not all of the data is there");
    }
    kante_client::pack::pack(&app, &links, index, &app.metadata, stamp.0, &out)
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
    let app = Arc::new(state::App::serving(&data)?);
    live::start(app.clone());
    profiles::start(app.clone());
    occupancy::start(app.clone());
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

    let rt = tokio::runtime::Builder::new_multi_thread().enable_all().build()?;
    rt.block_on(async move {
        use tower_http::{compression::CompressionLayer, services::ServeDir};
        let limits = limits::Limits::default();
        let grpc_routes = tonic::service::Routes::new(grpc::service(app.clone()))
            .into_axum_router()
            .layer(axum::middleware::from_fn_with_state(limits.clone(), limits::questions))
            .layer(tonic_web::GrpcWebLayer::new());
        let mut router = overlay::routes(app.clone(), &data.join("client"))
            .merge(preview::routes(app.clone()))
            .layer(axum::middleware::from_fn_with_state(limits, limits::pages))
            .merge(grpc_routes);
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
        } else {
            bail!("kante probe [--url URL] --meta");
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
}
