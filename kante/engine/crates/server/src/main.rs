//! `kante` — data build pipeline and HTTP server.
//!
//! ```text
//! kante build [--data DIR] [--walk-bbox S,W,N,E] [--only a,b] [--force] [--without-register]
//! kante clip --in REGION.osm.pbf --out OUT.osm.pbf [--data DIR] [--gtfs GTFS.zip] [--near-m 3000] [--far-m 600]
//! kante serve [--data DIR] [--port 8080] [--bind 0.0.0.0] [--app DIR] [--shares DIR] [--share-app URL]
//! kante probe [--url http://127.0.0.1:8080] --meta | --search QUERY
//! kante features [--data DIR]
//! kante wikidata-wanted [--data DIR] [--pbf FILE]
//! kante vapid --subject mailto:ADDRESS [--data DIR]
//! ```

mod alternatives;
mod api;
mod build;
mod clip;
mod model;
mod formation;
mod grpc;
mod live;
mod manifest;
mod moment;
mod identify;
mod liveapi;
mod motion;
mod pb;
mod occupancy;
mod profiles;
mod plan;
mod probe;
mod push;
mod shares;
mod liveshares;
mod situations;
mod state;
mod warm;
mod webpush;
mod wire;

use anyhow::{bail, Context, Result};
use std::path::PathBuf;
use std::sync::Arc;

/// Counts the heap (`kante_core::mem`): the memory each cache takes, logged with `KANTE_MEM=1`.
#[global_allocator]
static ALLOC: kante_core::mem::CountingAlloc = kante_core::mem::CountingAlloc;

pub struct Args {
    flags: Vec<(String, Option<String>)>,
}

impl Args {
    fn parse(raw: &[String]) -> Result<Args> {
        let mut flags = Vec::new();
        let mut i = 0;
        while i < raw.len() {
            let a = &raw[i];
            let Some(name) = a.strip_prefix("--") else { bail!("unexpected argument {a:?}") };
            if let Some((k, v)) = name.split_once('=') {
                flags.push((k.to_string(), Some(v.to_string())));
            } else if i + 1 < raw.len() && !raw[i + 1].starts_with("--") {
                flags.push((name.to_string(), Some(raw[i + 1].clone())));
                i += 1;
            } else {
                flags.push((name.to_string(), None));
            }
            i += 1;
        }
        Ok(Args { flags })
    }
    pub fn get(&self, name: &str) -> Option<&str> {
        self.flags.iter().find(|f| f.0 == name).and_then(|f| f.1.as_deref())
    }
    pub fn has(&self, name: &str) -> bool {
        self.flags.iter().any(|f| f.0 == name)
    }
    pub fn data_dir(&self) -> PathBuf {
        self.get("data").map(PathBuf::from).or_else(|| std::env::var_os("KANTE_DATA").map(PathBuf::from)).unwrap_or_else(|| PathBuf::from("data"))
    }
}

fn main() -> Result<()> {
    let raw: Vec<String> = std::env::args().skip(1).collect();
    let (cmd, rest) = match raw.split_first() {
        Some((c, r)) => (c.as_str(), r),
        None => ("help", &[][..]),
    };
    let args = Args::parse(rest)?;
    match cmd {
        "build" => build::run(&args),
        "clip" => clip::run(&args),
        "serve" => serve(&args),
        "probe" => probe::run(&args),
        "features" => features(&args),
        "wikidata-wanted" => wikidata_wanted(&args),
        "vapid" => vapid(&args),
        _ => {
            eprintln!("usage:\n  kante build [--data DIR] [--walk-bbox S,W,N,E] [--only timetable,osm,doors,elevation,links,shapes,search] [--force] [--without-register]\n  kante serve [--data DIR] [--port 8080] [--bind 0.0.0.0] [--app DIR] [--shares DIR] [--share-app URL]\n  kante probe [--url http://127.0.0.1:8080] --meta | --search QUERY\n  kante features [--data DIR]\n  kante wikidata-wanted [--data DIR] [--pbf FILE]\n  kante vapid --subject mailto:ADDRESS [--data DIR]");
            Ok(())
        }
    }
}

/// The features GetMeta would list for the data at `--data` (`api::features`), as `kante probe --meta` prints them
/// (`features=a,b,…`), without serving: the data is loaded as `kante serve` loads it, the occupancy forecast too. What
/// deploy/deploy.sh compares with the running engine's before it switches to a new release.
fn features(args: &Args) -> Result<()> {
    let app = state::App::load(&args.data_dir())?;
    occupancy::load_now(&app);
    if let Some(v) = push::vapid_of(&args.data_dir()) {
        let _ = app.push_key.set(v.public_key().to_string());
    }
    println!("features={}", api::features(&app).join(","));
    Ok(())
}

/// The Wikidata items whose photos and logos the search index of the extract (`--pbf`, else those of Switzerland and
/// Liechtenstein in `<data>/raw`) would show, one a line on stdout: what kante/scripts/wikidata-pictures.py fetches into `raw/wikidata/pictures.tsv`.
fn wikidata_wanted(args: &Args) -> Result<()> {
    use std::io::Write;
    let pbfs = match args.get("pbf") {
        Some(p) => vec![PathBuf::from(p)],
        None => build::extracts(&args.data_dir(), false),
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

/// Makes the engine's VAPID key for Web Push (webpush.rs) in `<data>/secrets/vapid.json`, once: a key already there
/// is kept (a new one would make every browser's subscription useless), and its public key printed.
fn vapid(args: &Args) -> Result<()> {
    let path = args.data_dir().join("secrets").join("vapid.json");
    if let Some(v) = webpush::Vapid::load(&path)? {
        println!("{} has a key already; its public key: {}", path.display(), v.public_key());
        return Ok(());
    }
    let Some(subject) = args.get("subject") else { bail!("--subject mailto:… (or https://…): whom a push service may write to about this engine") };
    let json = webpush::Vapid::generate(subject)?;
    std::fs::create_dir_all(path.parent().context("no folder")?)?;
    {
        use std::io::Write;
        #[cfg(unix)]
        use std::os::unix::fs::OpenOptionsExt;
        let mut o = std::fs::OpenOptions::new();
        o.write(true).create_new(true);
        #[cfg(unix)]
        o.mode(0o600);
        o.open(&path).with_context(|| path.display().to_string())?.write_all(json.as_bytes())?;
    }
    let v = webpush::Vapid::load(&path)?.context("written, not read back")?;
    println!("wrote {}; its public key: {}\nrestart the engine to send push messages", path.display(), v.public_key());
    Ok(())
}

/// Seconds a search's working memory stays unused before it goes back to the system.
const IDLE_SCRATCH_S: u64 = 60;

fn serve(args: &Args) -> Result<()> {
    let data = args.data_dir();
    let app = state::App::load(&data)?;
    // Web Push (push.rs): with the engine's VAPID key, GetMeta lists "push" and its key
    let push = push::Push::open(&data);
    if let Some(k) = push.key() {
        let _ = app.push_key.set(k.to_string());
    }
    let app = Arc::new(app);
    push.start(app.clone());
    live::start(app.clone());
    profiles::start(app.clone());
    occupancy::start(app.clone());
    warm::start(app.clone());
    // GetMeta's count of sloped edges reads every edge's slope: once, beside the start, not in the first request
    std::thread::spawn({
        let app = app.clone();
        move || drop(api::meta_of(&app))
    });
    // the searches' working memory nobody used for a while goes back to the system (`kante_core::pool`)
    std::thread::spawn(|| loop {
        std::thread::sleep(std::time::Duration::from_secs(10));
        if kante_core::pool::trim(std::time::Duration::from_secs(IDLE_SCRATCH_S)) > 0 {
            #[cfg(all(target_os = "linux", target_env = "gnu"))]
            // SAFETY: malloc_trim only releases free heap memory; no Rust object is touched.
            unsafe {
                libc::malloc_trim(0);
            }
        }
    });
    eprintln!("memory: {}", kante_core::mem::line());
    if kante_core::mem::report() {
        // what serving adds (caches of days, walks, live data): every 20 s while KANTE_MEM is set
        std::thread::spawn(|| loop {
            std::thread::sleep(std::time::Duration::from_secs(20));
            eprintln!("mem: {}; {}", kante_core::mem::line(), kante_core::mem::scratch_line());
        });
    }

    let port: u16 = args.get("port").map(|p| p.parse()).transpose().context("--port")?.unwrap_or(8080);
    let bind = args.get("bind").unwrap_or("0.0.0.0").to_string();
    let app_dir = PathBuf::from(args.get("app").unwrap_or("app/dist"));
    // Shared journeys (shares.rs): kept in <data>/shares; their short links lead to the app at --share-app
    let shares_dir = args.get("shares").map(PathBuf::from).unwrap_or_else(|| data.join("shares"));
    let share_app = args.get("share-app").map(str::to_string).or_else(|| std::env::var("KANTE_SHARE_APP").ok()).unwrap_or_else(|| shares::DEFAULT_APP.to_string());
    let shares = shares::Shares::open(shares_dir, share_app);

    let rt = tokio::runtime::Builder::new_multi_thread().enable_all().build()?;
    rt.block_on(async move {
        use tower_http::compression::CompressionLayer;
        use tower_http::services::ServeDir;
        let stopping = app.shutdown.clone();
        // The API (kante/proto) over gRPC and gRPC-Web (browsers), on the same address as the app's files
        let grpc = tonic::service::Routes::new(grpc::service(app.clone(), shares.clone(), push.clone())).into_axum_router().layer(tonic_web::GrpcWebLayer::new());
        let mut router = shares::routes(shares).merge(grpc).merge(gone_json_api());
        if app_dir.join("index.html").exists() {
            // Single-page app: an unknown page address falls back to index.html, but a missing file (a script, a
            // chunk or data of another build of the app) is a 404, so the app can tell it was updated and reload
            // (src/lazy.ts) rather than run index.html as the script it asked for (an add-on's code, say).
            let index = app_dir.join("index.html");
            let missing = move |uri: axum::http::Uri| {
                let index = index.clone();
                async move { app_fallback(uri.path(), &index) }
            };
            let files = ServeDir::new(&app_dir).fallback(axum::handler::HandlerWithoutStateExt::into_service(missing));
            router = router.fallback_service(files);
        } else {
            eprintln!("note: {} has no index.html; serving the API only (build the app with `npm run build` in app/)", app_dir.display());
            // an unknown path is not there (the gRPC routes' own fallback would answer it 400, as a bad gRPC request)
            router = router.fallback(|| async { axum::http::StatusCode::NOT_FOUND });
        }
        // Any page may ask (the app on GitHub Pages, a copy on this machine); a browser asks once a day whether it may
        // (a gRPC-Web request is never a "simple" one, so without max_age it would ask before every request).
        let cors = tower_http::cors::CorsLayer::permissive().max_age(std::time::Duration::from_secs(86_400));
        let router = router.layer(axum::middleware::from_fn(server_timing)).layer(CompressionLayer::new().compress_when(Compressible)).layer(cors);
        let listener = tokio::net::TcpListener::bind((bind.as_str(), port)).await.with_context(|| format!("bind {bind}:{port}"))?;
        eprintln!("listening on http://{bind}:{port}");
        axum::serve(listener, router)
            .with_graceful_shutdown(async move {
                stop_signal().await;
                // End the event streams, else they keep the server up until it is killed.
                stopping.send_replace(true); // kept for streams that subscribe after this
            })
            .await?;
        // the watches of Web Push kept as they are now (the push thread keeps them every 15 s): none lost to a deploy
        push.flush();
        Ok(())
    })
}

/// Ctrl-C, or SIGTERM (systemd stopping the engine, a deploy).
async fn stop_signal() {
    #[cfg(unix)]
    {
        use tokio::signal::unix::{signal, SignalKind};
        if let Ok(mut term) = signal(SignalKind::terminate()) {
            tokio::select! {
                _ = tokio::signal::ctrl_c() => {}
                _ = term.recv() => {}
            }
            return;
        }
    }
    let _ = tokio::signal::ctrl_c().await;
}

/// Says in each answer how long the server took for it, from the request to the answer ready to send (its message
/// built; encoding and compressing it, a few ms, come after): `server-timing: engine;dur=12.3`, in ms. A client
/// tells the server's time from the way there and back with it (tools/perf/kante-latency.mts); a page of another
/// origin too, by `timing-allow-origin` (Resource Timing's `serverTiming`) and the CORS layer, which exposes every
/// header. A stream's is the time until it starts.
async fn server_timing(req: axum::extract::Request, next: axum::middleware::Next) -> axum::response::Response {
    use axum::http::HeaderValue;
    let t0 = std::time::Instant::now();
    let mut res = next.run(req).await;
    let ms = t0.elapsed().as_secs_f64() * 1e3;
    if let Ok(v) = HeaderValue::from_str(&format!("engine;dur={ms:.1}")) {
        res.headers_mut().append("server-timing", v);
        res.headers_mut().insert("timing-allow-origin", HeaderValue::from_static("*"));
    }
    res
}

/// The JSON API (/api/…) that the protobuf one replaced: a copy of the app from before it (an open tab, an installed
/// app not yet reloaded) is told 503 Service Unavailable with an error it shows, rather than 404 or the app's
/// index.html, so it says the server is unavailable rather than that nothing was found. Remove after 31 January 2027,
/// some weeks after the app that speaks protobuf is live.
fn gone_json_api() -> axum::Router {
    use axum::http::StatusCode;
    let gone = || async { (StatusCode::SERVICE_UNAVAILABLE, axum::Json(serde_json::json!({ "error": "this server no longer has the JSON API: reload the app" }))) };
    axum::Router::new().route("/api", axum::routing::any(gone)).route("/api/{*rest}", axum::routing::any(gone))
}

/// What is compressed (when the client takes it): what tower-http compresses by default, and gRPC-Web answers, but not
/// the live stream (`x-accel-buffering: no`: compressed, its messages would be held back until enough had come).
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

/// What the app's server answers for a path that is not a file of the app: index.html for a page address (no file
/// extension in its last part: "/", "/journey"), else 404 Not Found ("/chunks/ar-3F2A.js", "/map-places/x.json").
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

/// A page address of the single-page app rather than a file: its last part has no extension.
fn is_page_address(path: &str) -> bool {
    !path.rsplit('/').next().unwrap_or("").contains('.')
}

#[cfg(test)]
mod tests {
    use super::{gone_json_api, is_page_address, server_timing};

    #[tokio::test]
    async fn every_answer_says_how_long_the_server_took() {
        use tower::ServiceExt;
        let slow = || async {
            tokio::time::sleep(std::time::Duration::from_millis(20)).await;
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
}
