//! What a browser that answers by itself (`kante-client`) needs of what is known right now: `/live/now` (delays and the
//! like, `Overlay`), `/live/profiles` and `/live/occupancy/<day>`. Each is one file, the same for everybody. And the
//! timetable and the map in pieces, `/client/`, if `kante client` has written them for this release.

use crate::{liveapi::run_heavy, state::App};
use axum::extract::{Path, State};
use axum::http::{header, HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::{body::Bytes, routing::get, Router};
use kante_answer::{file, overlay::Overlay};
use parking_lot::Mutex;
use std::collections::HashMap;
use std::sync::{Arc, LazyLock, OnceLock};
use tokio::sync::Semaphore;

/// What all of them are but `release.json`; the browser unpacks them itself.
pub const PACKED: &str = "application/gzip";

type Made = Option<(String, Bytes)>;
struct Files {
    app: Arc<App>,
    trips: OnceLock<u64>,
    now: Mutex<Made>,
    profiles: Mutex<Made>,
    days: Mutex<HashMap<i32, (String, Bytes)>>,
}

impl Files {
    fn occupancy(&self) -> Option<(i32, i32, u64)> {
        let f = self.app.occupancy.read().clone();
        f.days.map(|(a, b)| (a, b, f.version))
    }
    fn profiles_version(&self) -> Option<u64> {
        let p = self.app.profiles.read();
        (!p.hop.is_empty() || !p.dwell.is_empty()).then_some(p.version)
    }
    /// Made anew when `tag` changes, by the first who asks: the others wait for it.
    fn file(
        slot: &Mutex<Made>,
        tag: String,
        make: impl FnOnce() -> anyhow::Result<Vec<u8>>,
    ) -> anyhow::Result<(String, Bytes)> {
        let mut slot = slot.lock();
        if let Some(f) = slot.as_ref().filter(|f| f.0 == tag) {
            return Ok(f.clone());
        }
        Ok(slot.insert((tag, make()?.into())).clone())
    }
    fn now(&self) -> anyhow::Result<(String, Bytes)> {
        let trips = *self.trips.get_or_init(|| self.app.tt.trips_fingerprint());
        let (occupancy, profiles) = (self.occupancy(), self.profiles_version());
        // (what is said of the feeds changes without new delays, too)
        let mut said = kante_core::util::Fnv(0xcbf2_9ce4_8422_2325);
        said.bytes(&prost::Message::encode_to_vec(&self.app.live.read().meta));
        let tag = format!(
            "{trips:x}-{}-{:x}-{:x}-{:x}",
            *self.app.live_tx.borrow(),
            said.0,
            occupancy.map_or(0, |o| o.2),
            profiles.unwrap_or(0)
        );
        Self::file(&self.now, tag, || {
            file::write_one(0, &Overlay { occupancy, profiles, ..Overlay::of(&self.app, trips) })
        })
    }
    fn day(&self, date: i32) -> anyhow::Result<Option<(String, Bytes)>> {
        let Some((_, _, v)) = self.occupancy().filter(|o| (o.0..=o.1).contains(&date)) else { return Ok(None) };
        // One day at a time: who asks for the same one meanwhile takes it from here.
        let (tag, mut days) = (format!("{v:x}-{date}"), self.days.lock());
        if let Some(f) = days.get(&date).filter(|f| f.0 == tag) {
            return Ok(Some(f.clone()));
        }
        let forecast = self.app.occupancy.read().clone();
        let made = (tag, Bytes::from(file::write_one(0, &forecast.day(date))?));
        days.retain(|_, f| f.0.starts_with(&format!("{v:x}-")));
        days.insert(date, made.clone());
        Ok(Some(made))
    }
}

/// At most two are made or waited for at once, beside everything else the server does. No older than asked for: `no-cache` lets
/// the browser keep it, but ask each time whether it is still the one.
async fn answer(
    headers: HeaderMap,
    make: impl FnOnce() -> anyhow::Result<Option<(String, Bytes)>> + Send + 'static,
) -> Response {
    static SLOTS: LazyLock<Arc<Semaphore>> = LazyLock::new(|| Arc::new(Semaphore::new(2)));
    let (tag, body) = match run_heavy(&SLOTS, make).await {
        Some(Ok(Some(f))) => f,
        Some(Ok(None)) => return StatusCode::NOT_FOUND.into_response(),
        e => {
            eprintln!("overlay: {:?}", e.map(|r| r.err()));
            return StatusCode::INTERNAL_SERVER_ERROR.into_response();
        }
    };
    let tag = format!("\"{tag}\"");
    let head = [
        (header::ETAG, tag.clone()),
        (header::CACHE_CONTROL, "no-cache".to_string()),
        (header::CONTENT_TYPE, PACKED.into()),
    ];
    if headers.get(header::IF_NONE_MATCH).is_some_and(|v| v.as_bytes() == tag.as_bytes()) {
        return (StatusCode::NOT_MODIFIED, head).into_response();
    }
    (head, body).into_response()
}

/// Only where there are files for a browser (`dir`, from `kante client`): without them nobody has a use for the rest.
pub fn routes(app: Arc<App>, dir: &std::path::Path) -> Router {
    if !dir.join("release.json").exists() {
        return Router::new();
    }
    let files = Arc::new(Files {
        app,
        trips: OnceLock::new(),
        now: Default::default(),
        profiles: Default::default(),
        days: Default::default(),
    });
    Router::new()
        .route("/live/now", get(|State(f): State<Arc<Files>>, h: HeaderMap| answer(h, move || f.now().map(Some))))
        .route(
            "/live/profiles",
            get(|State(f): State<Arc<Files>>, h: HeaderMap| {
                answer(h, move || {
                    let Some(v) = f.profiles_version() else { return Ok(None) };
                    Files::file(&f.profiles, format!("{v:x}"), || file::write_one(0, &*f.app.profiles.read())).map(Some)
                })
            }),
        )
        .route(
            "/live/occupancy/{day}",
            get(|State(f): State<Arc<Files>>, Path(day): Path<i32>, h: HeaderMap| answer(h, move || f.day(day))),
        )
        .with_state(files)
        .merge(self::files(dir))
}

/// `release.json` says which folder to load from; what is in that never changes.
fn files(dir: &std::path::Path) -> Router {
    async fn keep(req: axum::extract::Request, next: axum::middleware::Next) -> Response {
        let now = req.uri().path().ends_with(".json");
        let mut res = next.run(req).await;
        let how = if now || !res.status().is_success() { "no-cache" } else { "public, max-age=31536000, immutable" };
        if !now {
            res.headers_mut().insert(header::CONTENT_TYPE, axum::http::HeaderValue::from_static(PACKED));
        }
        res.headers_mut().insert(header::CACHE_CONTROL, axum::http::HeaderValue::from_static(how));
        res
    }
    Router::new()
        .nest_service("/client", tower_http::services::ServeDir::new(dir))
        .layer(axum::middleware::from_fn(keep))
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::body::Body;
    use axum::http::Request;
    use http_body_util::BodyExt;
    use kante_answer::occupancy::{Call, Forecast};
    use kante_answer::profiles::{Profiles, ALL_DAY, MISSING};
    use kante_core::Timetable;
    use std::path::PathBuf;
    use std::sync::atomic::{AtomicU64, Ordering};
    use tower::ServiceExt;

    struct TempDir(PathBuf);
    impl TempDir {
        fn new(name: &str) -> Self {
            static SEQ: AtomicU64 = AtomicU64::new(0);
            let base = std::env::temp_dir();
            let pid = std::process::id();
            loop {
                let n = SEQ.fetch_add(1, Ordering::Relaxed);
                let path = base.join(format!("kante-overlay-{name}-{pid}-{n}"));
                match std::fs::create_dir(&path) {
                    Ok(()) => return Self(path),
                    Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => continue,
                    Err(e) => panic!("failed to create temp dir {}: {e}", path.display()),
                }
            }
        }
    }
    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    async fn send(router: &Router, path: &str, if_none_match: Option<&str>) -> (StatusCode, HeaderMap, Bytes) {
        let mut req = Request::get(path);
        if let Some(tag) = if_none_match {
            req = req.header(header::IF_NONE_MATCH, tag);
        }
        let res = router.clone().oneshot(req.body(Body::empty()).unwrap()).await.unwrap();
        let status = res.status();
        let headers = res.headers().clone();
        let body = res.into_body().collect().await.unwrap().to_bytes();
        (status, headers, body)
    }

    fn header_str(h: &HeaderMap, name: header::HeaderName) -> Option<&str> {
        h.get(name).and_then(|v| v.to_str().ok())
    }

    #[tokio::test]
    async fn routes_disabled_without_release_json() {
        let dir = TempDir::new("empty");
        let app = Arc::new(App::bare(Timetable::default()));
        let router = routes(app, &dir.0);

        for path in ["/live/now", "/live/profiles", "/live/occupancy/20000", "/client/release.json"] {
            let (status, _, _) = send(&router, path, None).await;
            assert_eq!(status, StatusCode::NOT_FOUND, "{path} should be 404 without release.json");
        }
    }

    #[tokio::test]
    async fn live_now_profiles_occupancy_and_client_asset_contracts() {
        let dir = TempDir::new("full");
        let release_json = br#"{"format":2,"release":"00000000000000ab"}"#;
        let asset_dir = dir.0.join("00000000000000ab");
        std::fs::create_dir(&asset_dir).unwrap();
        std::fs::write(dir.0.join("release.json"), release_json).unwrap();
        std::fs::write(asset_dir.join("base.bin"), b"packed-binary-payload").unwrap();

        let app = Arc::new(App::bare(Timetable::default()));
        let router = routes(app.clone(), &dir.0);

        // /live/now: 200 gzip + ETag + no-cache, then 304 on matching If-None-Match.
        let (status, headers, body) = send(&router, "/live/now", None).await;
        assert_eq!(status, StatusCode::OK);
        assert_eq!(header_str(&headers, header::CONTENT_TYPE), Some("application/gzip"));
        assert_eq!(header_str(&headers, header::CACHE_CONTROL), Some("no-cache"));
        let etag = header_str(&headers, header::ETAG).expect("ETag on /live/now").to_string();
        assert!(etag.starts_with('"') && etag.ends_with('"'));
        let decoded: Overlay = file::read_one(&body, 0).unwrap();
        assert_eq!((decoded.trips, decoded.occupancy, decoded.profiles), (app.tt.trips_fingerprint(), None, None));

        let (status, headers_304, body_304) = send(&router, "/live/now", Some(&etag)).await;
        assert_eq!(status, StatusCode::NOT_MODIFIED);
        assert!(body_304.is_empty());
        assert_eq!(header_str(&headers_304, header::ETAG), Some(etag.as_str()));
        assert_eq!(header_str(&headers_304, header::CACHE_CONTROL), Some("no-cache"));
        assert_eq!(header_str(&headers_304, header::CONTENT_TYPE), Some("application/gzip"));

        // Bumping live state invalidates the previous ETag.
        app.bump_live();
        let (status, headers_next, _) = send(&router, "/live/now", Some(&etag)).await;
        assert_eq!(status, StatusCode::OK);
        let etag2 = header_str(&headers_next, header::ETAG).unwrap();
        assert_ne!(etag2, etag);

        // /live/profiles: 404 when empty, 200 gzip + 304 when loaded.
        let (status, _, _) = send(&router, "/live/profiles", None).await;
        assert_eq!(status, StatusCode::NOT_FOUND);
        {
            let mut p = app.profiles.write();
            let mut row = [MISSING; ALL_DAY + 1];
            row[ALL_DAY] = 180;
            p.hop.insert((0, 1), row);
            p.version = 0x2a;
        }
        let (status, headers, body) = send(&router, "/live/profiles", None).await;
        assert_eq!(status, StatusCode::OK);
        assert_eq!(header_str(&headers, header::CONTENT_TYPE), Some("application/gzip"));
        assert_eq!(header_str(&headers, header::CACHE_CONTROL), Some("no-cache"));
        assert_eq!(header_str(&headers, header::ETAG), Some("\"2a\""));
        let decoded_profiles: Profiles = file::read_one(&body, 0).unwrap();
        assert_eq!(decoded_profiles.hop.get(&(0, 1)).map(|r| r[ALL_DAY]), Some(180));

        let (status, _, body_304) = send(&router, "/live/profiles", Some("\"2a\"")).await;
        assert_eq!(status, StatusCode::NOT_MODIFIED);
        assert!(body_304.is_empty());

        // /live/occupancy/{day}: 404 when unloaded or out-of-range, 200 gzip + 304 in-range.
        let (status, _, _) = send(&router, "/live/occupancy/20000", None).await;
        assert_eq!(status, StatusCode::NOT_FOUND);
        {
            let mut f = Forecast { days: Some((20_000, 20_001)), version: 0x7, ..Default::default() };
            f.calls.push(Call { uic: 8507000, secs: 36_000, first: 1, second: 2 });
            f.trains.insert((11, 20_000, 701), (0, 1));
            *app.occupancy.write() = Arc::new(f);
        }
        for oob in ["/live/occupancy/19999", "/live/occupancy/20002"] {
            let (status, _, _) = send(&router, oob, None).await;
            assert_eq!(status, StatusCode::NOT_FOUND, "{oob} should be 404");
        }
        let (status, headers, body) = send(&router, "/live/occupancy/20000", None).await;
        assert_eq!(status, StatusCode::OK);
        assert_eq!(header_str(&headers, header::CONTENT_TYPE), Some("application/gzip"));
        assert_eq!(header_str(&headers, header::CACHE_CONTROL), Some("no-cache"));
        assert_eq!(header_str(&headers, header::ETAG), Some("\"7-20000\""));
        let decoded_day: Forecast = file::read_one(&body, 0).unwrap();
        assert_eq!(decoded_day.at(11, 20_000, 701, 8507000, 36_000), Some((1, 2)));

        let (status, _, body_304) = send(&router, "/live/occupancy/20000", Some("\"7-20000\"")).await;
        assert_eq!(status, StatusCode::NOT_MODIFIED);
        assert!(body_304.is_empty());

        // /client/*.json: no-cache and preserves JSON content type (not forced to gzip).
        let (status, headers, body) = send(&router, "/client/release.json", None).await;
        assert_eq!(status, StatusCode::OK);
        assert_eq!(header_str(&headers, header::CACHE_CONTROL), Some("no-cache"));
        assert_ne!(header_str(&headers, header::CONTENT_TYPE), Some("application/gzip"));
        assert_eq!(body.as_ref(), release_json);

        // /client/* binary asset: application/gzip + immutable cache header.
        let (status, headers, body) = send(&router, "/client/00000000000000ab/base.bin", None).await;
        assert_eq!(status, StatusCode::OK);
        assert_eq!(header_str(&headers, header::CONTENT_TYPE), Some("application/gzip"));
        assert_eq!(header_str(&headers, header::CACHE_CONTROL), Some("public, max-age=31536000, immutable"));
        assert_eq!(body.as_ref(), b"packed-binary-payload");

        // /client/* missing asset: 404 with no-cache (not immutable).
        let (status, headers, _) = send(&router, "/client/00000000000000ab/missing.bin", None).await;
        assert_eq!(status, StatusCode::NOT_FOUND);
        assert_eq!(header_str(&headers, header::CACHE_CONTROL), Some("no-cache"));
    }
}
