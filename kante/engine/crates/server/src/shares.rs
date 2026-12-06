//! Shared journeys: what the app's Share button sends (`src/shared-journey.ts`), kept under a short random id so
//! the link people pass on is short (`https://kante.omniroute.app/s/Ab3dE6fG9h`) and still carries everything: both
//! ends as they were, the time, the exact rides and the description.
//!
//! - `POST /api/shares` with the journey → `{ id, app }` (201). `app` is where `/s/{id}` leads: the app can tell
//!   from it whether a link to `/s/` reaches it, or should point at itself (`…#s={id}`, a development copy).
//! - `GET /api/shares/{id}` → the journey as it was sent (404 when there is none).
//! - `GET /s/{id}` → a small page for people and link previews (the journey's two ends and times in its title and
//!   description) that goes on to the app at `{app}#s={id}`. `app` is fixed by the engine (`--share-app`), never
//!   taken from a request, so a link can only lead to the app.
//!
//! One JSON file per journey, `<data>/shares/<first 2 characters>/<id>.json` (deploy/ links `<data>/shares` to a
//! folder outside the release, so links outlive deploys). Ids are 10 random characters of [0-9A-Za-z] from the
//! operating system (59 bits: they cannot be guessed). What may be written is bounded: the size and fields of a
//! journey, writes per address and in all per hour, and the number of journeys kept; the same journey shared again
//! gets the id it had (and costs nothing), and a journey is removed 400 days after it was shared (looked for daily).

use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::{header, HeaderMap, StatusCode};
use axum::response::{Html, IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Json, Router};
use parking_lot::Mutex;
use rustc_hash::FxHashMap;
use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;

pub const DEFAULT_APP: &str = "https://justmycode37.github.io/Santiago-de-Claude/";
const ID_LEN: usize = 10;
const ALPHABET: &[u8; 62] = b"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";
const MAX_BODY: usize = 16 * 1024;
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

/// A shared journey (`SharedJourney` in the app): `at` in Unix seconds, `rides` as the app's `ridesOf()` gives them
/// (trip|service day|boarding seq|alighting seq, space-separated; empty for a walk).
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
    /// The sender's routing settings (walking speed, changes, …, as `/api/plan` takes them): the app looks for the rides
    /// with them when the receiver's own settings do not offer them. Kept as sent; at most 2 KB.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub options: Option<serde_json::Map<String, serde_json::Value>>,
    /// The rides that make the connection what it is (a bus, tram or metro to the first train or from the last left
    /// out), of the form of `rides`, when that is not all of them: the receiver may get to them another way.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub core: Option<String>,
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

/// A journey that may be kept: both ends named and on the earth, a time within about a year of now (there is no
/// timetable further out), rides of the app's form, text of bounded length.
pub fn valid(s: &Shared, now: i64) -> bool {
    end_ok(&s.from)
        && end_ok(&s.to)
        && (s.mode == "dep" || s.mode == "arr")
        && s.at.checked_sub(now).is_some_and(|d| d.unsigned_abs() <= 400 * 86_400)
        && rides_ok(&s.rides)
        && s.core.as_deref().is_none_or(|c| !c.is_empty() && rides_ok(c))
        && text_ok(&s.description, 4_000, true)
        && s.options.as_ref().is_none_or(|o| serde_json::to_string(o).is_ok_and(|j| j.len() <= 2_000))
}

/// Rides as the app's `ridesOf()` gives them: trip|service day|boarding seq|alighting seq, space-separated.
fn rides_ok(rides: &str) -> bool {
    rides.len() <= 2_000
        && !rides.chars().any(|c| c.is_control())
        && rides.split(' ').filter(|r| !r.is_empty()).all(|r| {
            let p: Vec<&str> = r.split('|').collect();
            p.len() == 4 && !p[0].is_empty() && !p[1].is_empty() && p[2].parse::<u32>().is_ok() && p[3].parse::<u32>().is_ok()
        })
}

pub fn valid_id(id: &str) -> bool {
    id.len() == ID_LEN && id.bytes().all(|b| b.is_ascii_alphanumeric())
}

fn new_id() -> std::io::Result<String> {
    let mut id = String::with_capacity(ID_LEN);
    let mut buf = [0u8; 32];
    while id.len() < ID_LEN {
        getrandom::getrandom(&mut buf).map_err(|e| std::io::Error::other(e.to_string()))?;
        // 248 = 4 × 62: bytes above it are left out, so each character is equally likely
        id.extend(buf.iter().filter(|&&b| b < 248).map(|&b| ALPHABET[(b % 62) as usize] as char).take(ID_LEN - id.len()));
    }
    Ok(id)
}

fn now_unix() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0)
}

pub struct Shares {
    dir: PathBuf,
    app: String,
    kept: AtomicUsize,
    /// Write times (Unix seconds) in the last hour, per client address and ("") in all.
    writes: Mutex<FxHashMap<String, Vec<i64>>>,
    /// The journeys kept since the engine started, by a hash of their JSON (keyed at random per start) → their id.
    seen: Mutex<FxHashMap<u64, String>>,
}

impl Shares {
    fn new(dir: PathBuf, app: String) -> Shares {
        Shares { dir, app, kept: AtomicUsize::new(0), writes: Mutex::new(FxHashMap::default()), seen: Mutex::new(FxHashMap::default()) }
    }

    /// The journeys in `dir`; `app` is where `/s/{id}` leads. Journeys shared more than 400 days ago are removed, at
    /// the start and then daily (in the background: the engine does not wait for it).
    pub fn open(dir: PathBuf, app: String) -> Arc<Shares> {
        let shares = Arc::new(Shares::new(dir, app));
        let s = Arc::downgrade(&shares);
        std::thread::spawn(move || {
            while let Some(s) = s.upgrade() {
                let n = s.sweep(std::time::Duration::from_secs(KEEP_DAYS * 86_400));
                s.kept.store(n, Ordering::Relaxed);
                drop(s);
                std::thread::sleep(std::time::Duration::from_secs(86_400));
            }
        });
        shares
    }

    fn key(json: &[u8]) -> u64 {
        use std::hash::{BuildHasher, Hash, Hasher};
        static KEYS: std::sync::OnceLock<std::collections::hash_map::RandomState> = std::sync::OnceLock::new();
        let mut h = KEYS.get_or_init(std::collections::hash_map::RandomState::new).build_hasher();
        json.hash(&mut h);
        h.finish()
    }

    /// The id `s` was kept under since the engine started, if it still is.
    pub fn known(&self, s: &Shared) -> Option<String> {
        let json = serde_json::to_vec(s).ok()?;
        let id = self.seen.lock().get(&Shares::key(&json))?.clone();
        (self.load(&id).as_ref() == Some(s)).then_some(id)
    }

    fn path(&self, id: &str) -> PathBuf {
        self.dir.join(&id[..2]).join(format!("{id}.json"))
    }

    /// Removes the journeys older than `age`; the number left.
    fn sweep(&self, age: std::time::Duration) -> usize {
        let mut left = 0;
        let Ok(shards) = std::fs::read_dir(&self.dir) else { return 0 };
        for shard in shards.flatten() {
            let Ok(files) = std::fs::read_dir(shard.path()) else { continue };
            for f in files.flatten() {
                let old = f.metadata().and_then(|m| m.modified()).ok().and_then(|t| t.elapsed().ok()).is_some_and(|e| e > age);
                if old {
                    let _ = std::fs::remove_file(f.path());
                } else {
                    left += 1;
                }
            }
        }
        left
    }

    /// Counts a write by `client`; false when it or everyone has written too much in the last hour.
    fn allow(&self, client: &str, now: i64) -> bool {
        let mut w = self.writes.lock();
        w.retain(|_, times| {
            times.retain(|&t| now - t < 3_600);
            !times.is_empty()
        });
        let all = w.get("").map_or(0, Vec::len);
        let mine = w.get(client).map_or(0, Vec::len);
        if all >= ALL_HOUR || mine >= PER_CLIENT_HOUR {
            return false;
        }
        w.entry(String::new()).or_default().push(now);
        w.entry(client.to_string()).or_default().push(now);
        true
    }

    /// Keeps `s` under a new id.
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
        if !valid_id(id) {
            return None;
        }
        serde_json::from_slice(&std::fs::read(self.path(id)).ok()?).ok()
    }
}

type S = State<Arc<Shares>>;

pub fn routes(shares: Arc<Shares>) -> Router {
    Router::new()
        .route("/api/shares", post(create).layer(DefaultBodyLimit::max(MAX_BODY)))
        .route("/api/shares/{id}", get(read))
        .route("/s/{id}", get(page))
        .with_state(shares)
}

fn refuse(status: StatusCode, msg: &str) -> Response {
    (status, Json(serde_json::json!({ "error": msg }))).into_response()
}

/// The address a write is counted against: the client's, as Cloudflare's tunnel passes it on (everything reaches the
/// engine from the tunnel on this machine), else one for all.
/// The address a request came from, as the tunnel in front of the engine tells it ("-" when it does not).
pub fn client(headers: &HeaderMap) -> String {
    // never "", which counts the writes of all
    headers.get("cf-connecting-ip").and_then(|v| v.to_str().ok()).filter(|v| !v.trim().is_empty()).unwrap_or("-").chars().take(64).collect()
}

async fn create(State(shares): S, headers: HeaderMap, body: Result<Json<Shared>, axum::extract::rejection::JsonRejection>) -> Response {
    let s = match body {
        Ok(Json(s)) => s,
        Err(e) => return refuse(e.status(), "not a journey"),
    };
    match keep(&shares, s, &client(&headers)).await {
        Ok((id, new)) => (if new { StatusCode::CREATED } else { StatusCode::OK }, Json(serde_json::json!({ "id": id, "app": shares.app }))).into_response(),
        Err((status, msg)) => refuse(status, msg),
    }
}

/// Keeps a shared journey sent by `client` (its address): its id, and whether it is new (false: the same journey was
/// kept before). Err: not a journey (BAD_REQUEST), too many (TOO_MANY_REQUESTS, INSUFFICIENT_STORAGE) or a failure.
pub async fn keep(shares: &Arc<Shares>, mut s: Shared, client: &str) -> Result<(String, bool), (StatusCode, &'static str)> {
    let now = now_unix();
    // to 10⁷ of a degree, as the protobuf API carries a position: the same journey is kept once, whichever way it came
    for e in [&mut s.from, &mut s.to] {
        e.lng_lat = e.lng_lat.map(|v| (v * 1e7).round() / 1e7);
    }
    if !valid(&s, now) {
        return Err((StatusCode::BAD_REQUEST, "not a journey"));
    }
    let sh = shares.clone();
    let again = s.clone();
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

/// The journey kept under `id`, if there is one.
pub async fn fetch(shares: &Arc<Shares>, id: String) -> Option<Shared> {
    let sh = shares.clone();
    tokio::task::spawn_blocking(move || sh.load(&id)).await.ok().flatten()
}

/// Where the links to shared journeys lead.
pub fn app_of(shares: &Shares) -> &str {
    &shares.app
}

async fn read(State(shares): S, Path(id): Path<String>) -> Response {
    match fetch(&shares, id).await {
        Some(s) => ([(header::CACHE_CONTROL, "public, max-age=86400, immutable")], Json(s)).into_response(),
        None => refuse(StatusCode::NOT_FOUND, "no such shared journey"),
    }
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

/// The page behind a short link: its title and description name the journey (in link previews too), and it goes on
/// to the app at once.
pub fn page_html(app: &str, id: &str, s: Option<&Shared>) -> String {
    let (title, desc) = match s {
        Some(s) => (
            format!("{} → {}", s.from.title, s.to.title),
            s.description.lines().next().filter(|l| !l.trim().is_empty()).unwrap_or("A journey by public transport").to_string(),
        ),
        None => ("Shared journey not found".to_string(), "This shared journey is not kept any more.".to_string()),
    };
    let to = if s.is_some() { format!("{app}#s={id}") } else { app.to_string() };
    let (title, desc, to) = (escape(&title), escape(&desc), escape(&to));
    // JSON keeps the address a valid script string ('<' is escaped too, so it cannot end the script)
    let to_js = serde_json::to_string(&format!("{app}#s={id}")).unwrap_or_default().replace('<', "\\u003c");
    let go = if s.is_some() { format!("<meta http-equiv=\"refresh\" content=\"0; url={to}\"><script>location.replace({to_js})</script>") } else { String::new() };
    format!(
        "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">\
<title>{title}</title><meta property=\"og:type\" content=\"website\"><meta property=\"og:title\" content=\"{title}\">\
<meta property=\"og:description\" content=\"{desc}\"><meta name=\"description\" content=\"{desc}\">{go}</head>\
<body style=\"font:16px system-ui,sans-serif;margin:2rem\"><p><strong>{title}</strong><br>{desc}</p><p><a href=\"{to}\">Open in the journey planner</a></p></body></html>"
    )
}

async fn page(State(shares): S, Path(id): Path<String>) -> Response {
    let sh = shares.clone();
    let key = id.clone();
    let s = tokio::task::spawn_blocking(move || sh.load(&key)).await.ok().flatten();
    let status = if s.is_some() { StatusCode::OK } else { StatusCode::NOT_FOUND };
    let id = if valid_id(&id) { id } else { String::new() };
    (
        status,
        [(header::CACHE_CONTROL, "public, max-age=3600"), (header::HeaderName::from_static("x-robots-tag"), "noindex"), (header::REFERRER_POLICY, "no-referrer")],
        Html(page_html(&shares.app, &id, s.as_ref())),
    )
        .into_response()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn trip(now: i64) -> Shared {
        Shared {
            from: End { title: "Bern, Bahnhof".into(), subtitle: None, lng_lat: [7.439134, 46.948831], kante_id: Some("st:8507000".into()) },
            to: End { title: "Café <A&B> \"1\"".into(), subtitle: Some("Zürich".into()), lng_lat: [8.54021, 47.37806], kante_id: None },
            mode: "dep".into(),
            at: now + 3_600,
            rides: "1.TA.91-8-B-j26-1.1.H|2026-12-02|3|5 7|2026-12-03|1|2".into(),
            description: "12:00 – 13:00 · IC 8 → Tram 6\n12:00 Bern → 12:56 Zürich HB · IC 8".into(),
            options: serde_json::json!({ "walkSpeed": 1.2, "transferMarginS": 120, "modes": ["rail"] }).as_object().cloned(),
            core: Some("7|2026-12-03|1|2".into()),
        }
    }

    fn temp_dir(name: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("kante-shares-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        d
    }

    #[test]
    fn a_journey_is_kept_and_read_back_whole() {
        let dir = temp_dir("roundtrip");
        let shares = Shares::open(dir.clone(), DEFAULT_APP.into());
        let s = trip(now_unix());
        let id = shares.save(&s).unwrap();
        assert!(valid_id(&id), "{id}");
        assert_eq!(shares.load(&id), Some(s.clone()));
        assert_eq!(shares.known(&s), Some(id.clone()), "the same journey again has its id");
        assert_eq!(shares.known(&Shared { description: "other".into(), ..s.clone() }), None);
        assert_eq!(shares.load("0000000000"), None);
        assert_eq!(shares.load("../../etc/x"), None);
        // what the app sends, field names and all
        let from_app: Shared = serde_json::from_str(
            r#"{"from":{"title":"A","lngLat":[7.4,46.9]},"to":{"title":"B","lngLat":[8.5,47.3],"kanteId":"st:1","subtitle":"x"},"mode":"arr","at":1796248780,"rides":"","description":""}"#,
        )
        .unwrap();
        assert_eq!(from_app.to.kante_id.as_deref(), Some("st:1"));
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn only_journeys_are_kept() {
        let now = now_unix();
        assert!(valid(&trip(now), now));
        let walk = Shared { rides: String::new(), description: String::new(), ..trip(now) };
        assert!(valid(&walk, now));
        let bad = [
            Shared { mode: "x".into(), ..trip(now) },
            Shared { at: now + 500 * 86_400, ..trip(now) },
            Shared { at: i64::MIN, ..trip(now) },
            Shared { at: i64::MAX, ..trip(now) },
            Shared { rides: "a|b|c".into(), ..trip(now) },
            Shared { rides: "a|b|1|x".into(), ..trip(now) },
            Shared { description: "x".repeat(4_001), ..trip(now) },
            Shared { description: "bell\u{7}".into(), ..trip(now) },
            Shared { from: End { title: " ".into(), ..trip(now).from }, ..trip(now) },
            Shared { to: End { lng_lat: [200.0, 0.0], ..trip(now).to }, ..trip(now) },
            Shared { to: End { title: "a\nb".into(), ..trip(now).to }, ..trip(now) },
            Shared { options: serde_json::json!({ "x": "y".repeat(2_000) }).as_object().cloned(), ..trip(now) },
            Shared { core: Some(String::new()), ..trip(now) },
            Shared { core: Some("a|b|1".into()), ..trip(now) },
        ];
        for b in &bad {
            assert!(!valid(b, now), "{b:?}");
        }
        assert!(serde_json::from_str::<Shared>(r#"{"from":{"title":"A","lngLat":[1,2],"photo":"x"},"to":{"title":"B","lngLat":[1,2]},"mode":"dep","at":1,"rides":""}"#).is_err());
    }

    #[test]
    fn ids_are_random_and_of_the_alphabet() {
        let ids: std::collections::HashSet<String> = (0..1000).map(|_| new_id().unwrap()).collect();
        assert_eq!(ids.len(), 1000);
        assert!(ids.iter().all(|i| valid_id(i)));
    }

    #[test]
    fn writes_are_limited_per_client_and_in_all() {
        let shares = Shares::new(PathBuf::new(), DEFAULT_APP.into());
        let t = 1_000_000;
        for _ in 0..PER_CLIENT_HOUR {
            assert!(shares.allow("1.2.3.4", t));
        }
        assert!(!shares.allow("1.2.3.4", t + 10));
        assert!(shares.allow("5.6.7.8", t + 10));
        assert!(shares.allow("1.2.3.4", t + 3_600), "an hour later it may again");
    }

    #[test]
    fn the_page_names_the_journey_and_leads_only_to_the_app() {
        let s = trip(now_unix());
        let html = page_html(DEFAULT_APP, "Ab3dE6fG9h", Some(&s));
        assert!(html.contains("<title>Bern, Bahnhof → Café &lt;A&amp;B&gt; &quot;1&quot;</title>"), "{html}");
        assert!(html.contains("og:description\" content=\"12:00 – 13:00 · IC 8 → Tram 6\""));
        assert!(html.contains("url=https://justmycode37.github.io/Santiago-de-Claude/#s=Ab3dE6fG9h\""));
        assert!(html.contains("location.replace(\"https://justmycode37.github.io/Santiago-de-Claude/#s=Ab3dE6fG9h\")"));
        assert!(!html.contains("<A&B>"));
        let gone = page_html(DEFAULT_APP, "Ab3dE6fG9h", None);
        assert!(gone.contains("not found") && !gone.contains("refresh") && !gone.contains("#s="));
    }

    #[test]
    fn old_journeys_are_swept() {
        let dir = temp_dir("sweep");
        let shares = Shares::open(dir.clone(), DEFAULT_APP.into());
        let id = shares.save(&trip(now_unix())).unwrap();
        assert_eq!(shares.sweep(std::time::Duration::from_secs(3_600)), 1);
        assert_eq!(shares.sweep(std::time::Duration::ZERO), 0);
        assert_eq!(shares.load(&id), None);
        let _ = std::fs::remove_dir_all(dir);
    }

    async fn call(router: Router, req: axum::http::Request<axum::body::Body>) -> (StatusCode, HeaderMap, String) {
        use http_body_util::BodyExt;
        use tower::ServiceExt;
        let res = router.oneshot(req).await.unwrap();
        let (parts, body) = res.into_parts();
        (parts.status, parts.headers, String::from_utf8(body.collect().await.unwrap().to_bytes().to_vec()).unwrap())
    }

    fn post(body: String, ip: &str) -> axum::http::Request<axum::body::Body> {
        axum::http::Request::post("/api/shares").header("content-type", "application/json").header("cf-connecting-ip", ip).body(body.into()).unwrap()
    }

    fn get(path: &str) -> axum::http::Request<axum::body::Body> {
        axum::http::Request::get(path).body(axum::body::Body::empty()).unwrap()
    }

    #[tokio::test]
    async fn over_http_a_link_leads_to_the_journey() {
        let dir = temp_dir("http");
        let router = routes(Shares::open(dir.clone(), "https://app.test/".into()));
        let s = trip(now_unix());
        let (status, _, body) = call(router.clone(), post(serde_json::to_string(&s).unwrap(), "1.2.3.4")).await;
        assert_eq!(status, StatusCode::CREATED, "{body}");
        let v: serde_json::Value = serde_json::from_str(&body).unwrap();
        let id = v["id"].as_str().unwrap().to_string();
        assert_eq!(v["app"], "https://app.test/");

        let (status, headers, body) = call(router.clone(), get(&format!("/api/shares/{id}"))).await;
        assert_eq!(status, StatusCode::OK);
        assert!(headers[header::CACHE_CONTROL].to_str().unwrap().contains("immutable"));
        assert_eq!(serde_json::from_str::<Shared>(&body).unwrap(), s);

        let (status, headers, body) = call(router.clone(), get(&format!("/s/{id}"))).await;
        assert_eq!(status, StatusCode::OK);
        assert!(headers[header::CONTENT_TYPE].to_str().unwrap().starts_with("text/html"));
        assert!(body.contains(&format!("https://app.test/#s={id}")));

        assert_eq!(call(router.clone(), get("/api/shares/0000000000")).await.0, StatusCode::NOT_FOUND);
        assert_eq!(call(router.clone(), get("/api/shares/..%2F..%2Fx")).await.0, StatusCode::NOT_FOUND);
        let (status, _, body) = call(router.clone(), get("/s/nope")).await;
        assert_eq!(status, StatusCode::NOT_FOUND);
        assert!(!body.contains("#s="));

        // not a journey, too big, too many
        assert!(call(router.clone(), post("{}".into(), "1.2.3.4")).await.0.is_client_error());
        let mut bad = s.clone();
        bad.mode = "x".into();
        assert_eq!(call(router.clone(), post(serde_json::to_string(&bad).unwrap(), "1.2.3.4")).await.0, StatusCode::BAD_REQUEST);
        assert_eq!(call(router.clone(), post("x".repeat(MAX_BODY + 1), "1.2.3.4")).await.0, StatusCode::PAYLOAD_TOO_LARGE);
        // the same journey again: its id, and no write counted
        let json = serde_json::to_string(&s).unwrap();
        for _ in 0..PER_CLIENT_HOUR + 5 {
            let (status, _, body) = call(router.clone(), post(json.clone(), "9.9.9.9")).await;
            assert_eq!(status, StatusCode::OK);
            assert!(body.contains(&id));
        }
        for i in 0..PER_CLIENT_HOUR {
            let other = Shared { description: format!("{i}"), ..s.clone() };
            assert_eq!(call(router.clone(), post(serde_json::to_string(&other).unwrap(), "9.9.9.9")).await.0, StatusCode::CREATED);
        }
        let more = Shared { description: "more".into(), ..s.clone() };
        assert_eq!(call(router.clone(), post(serde_json::to_string(&more).unwrap(), "9.9.9.9")).await.0, StatusCode::TOO_MANY_REQUESTS);
        let _ = std::fs::remove_dir_all(dir);
    }
}
