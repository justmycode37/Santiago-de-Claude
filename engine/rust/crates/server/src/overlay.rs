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
    now_v4: Mutex<Made>,
    profiles: Mutex<Made>,
    days: Mutex<HashMap<i32, (String, Bytes)>>,
    days_v4: Mutex<HashMap<i32, (String, Bytes)>>,
}

impl Files {
    fn occupancy(&self) -> Option<(i32, i32, u64)> {
        let f = self.app.occupancy.read().clone();
        f.days.map(|(a, b)| (a, b, f.version))
    }
    fn occupancy_secs(&self) -> Option<(kante_core::time::Secs, kante_core::time::Secs)> {
        self.app.occupancy.read().compute_secs_range()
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
    fn now_tag(&self) -> (u64, Option<(i32, i32, u64)>, Option<u64>, String) {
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
        (trips, occupancy, profiles, tag)
    }
    fn now(&self) -> anyhow::Result<(String, Bytes)> {
        let (trips, occupancy, profiles, tag) = self.now_tag();
        Self::file(&self.now, tag, || {
            file::write_one(0, &Overlay { occupancy, profiles, ..Overlay::of(&self.app, trips) })
        })
    }
    fn now_v4(&self) -> anyhow::Result<(String, Bytes)> {
        let (trips, occupancy, profiles, tag) = self.now_tag();
        let occupancy_secs = self.occupancy_secs();
        Self::file(&self.now_v4, format!("v4-{tag}"), || {
            let overlay = Overlay { occupancy, profiles, occupancy_secs, ..Overlay::of(&self.app, trips) };
            file::write_v4(0, |w| overlay.write_v4(w))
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
    fn day_v4(&self, date: i32) -> anyhow::Result<Option<(String, Bytes)>> {
        let Some((_, _, v)) = self.occupancy().filter(|o| (o.0..=o.1).contains(&date)) else { return Ok(None) };
        let (tag, mut days) = (format!("v4-{v:x}-{date}"), self.days_v4.lock());
        if let Some(f) = days.get(&date).filter(|f| f.0 == tag) {
            return Ok(Some(f.clone()));
        }
        let forecast = self.app.occupancy.read().clone();
        let made = (tag, Bytes::from(file::write_v4(0, |w| forecast.write_day_v4(date, w))?));
        days.retain(|_, f| f.0.starts_with(&format!("v4-{v:x}-")));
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

/// Serve the release verified during startup alongside the live overlays.
pub fn routes(app: Arc<App>, dir: &std::path::Path) -> Router {
    let files = Arc::new(Files {
        app,
        trips: OnceLock::new(),
        now: Default::default(),
        now_v4: Default::default(),
        profiles: Default::default(),
        days: Default::default(),
        days_v4: Default::default(),
    });
    Router::new()
        .route("/live/now", get(|State(f): State<Arc<Files>>, h: HeaderMap| answer(h, move || f.now().map(Some))))
        .route("/live/v4/now", get(|State(f): State<Arc<Files>>, h: HeaderMap| answer(h, move || f.now_v4().map(Some))))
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
        .route(
            "/live/v4/occupancy/{day}",
            get(|State(f): State<Arc<Files>>, Path(day): Path<i32>, h: HeaderMap| answer(h, move || f.day_v4(day))),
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
