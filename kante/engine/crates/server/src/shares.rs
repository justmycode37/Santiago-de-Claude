//! Shared journeys: persisted under `<data>/shares/<2 chars>/<id>.json` and served via `/s/{id}` and gRPC.

use axum::extract::{Path, State};
use axum::http::{header, HeaderMap, StatusCode};
use axum::response::{Html, IntoResponse, Response};
use axum::routing::get;
use axum::Router;
use parking_lot::Mutex;
use rustc_hash::FxHashMap;
use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;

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
        && (s.mode == "dep" || s.mode == "arr")
        && s.at.checked_sub(now).is_some_and(|d| d.unsigned_abs() <= 400 * 86_400)
        && rides_ok(&s.rides)
        && s.core.as_deref().is_none_or(|c| !c.is_empty() && rides_ok(c))
        && text_ok(&s.description, 4_000, true)
        && s.options.as_ref().is_none_or(|o| serde_json::to_string(o).is_ok_and(|j| j.len() <= 2_000))
}

fn rides_ok(rides: &str) -> bool {
    rides.len() <= 2_000
        && !rides.chars().any(char::is_control)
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
        id.extend(buf.iter().filter(|&&b| b < 248).map(|&b| ALPHABET[(b % 62) as usize] as char).take(ID_LEN - id.len()));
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
        Shares { dir, app, kept: AtomicUsize::new(0), writes: Mutex::new(FxHashMap::default()), seen: Mutex::new(FxHashMap::default()) }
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
        let json = serde_json::to_vec(s).ok()?;
        let id = self.seen.lock().get(&Shares::key(&json))?.clone();
        (self.load(&id).as_ref() == Some(s)).then_some(id)
    }

    fn path(&self, id: &str) -> PathBuf {
        self.dir.join(&id[..2]).join(format!("{id}.json"))
    }

    fn sweep(&self, age: std::time::Duration) -> usize {
        let Ok(shards) = std::fs::read_dir(&self.dir) else { return 0 };
        let mut left = 0;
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
    headers.get("cf-connecting-ip").and_then(|v| v.to_str().ok()).filter(|v| !v.trim().is_empty()).unwrap_or("-").chars().take(64).collect()
}

pub async fn keep(shares: &Arc<Shares>, mut s: Shared, client: &str) -> Result<(String, bool), (StatusCode, &'static str)> {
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

pub fn app_of(shares: &Shares) -> &str {
    &shares.app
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
            s.description.lines().next().filter(|l| !l.trim().is_empty()).unwrap_or("A journey by public transport").to_string(),
        ),
        None => ("Shared journey not found".to_string(), "This shared journey is not kept any more.".to_string()),
    };
    let to = if s.is_some() { format!("{app}#s={id}") } else { app.to_string() };
    let (title, desc, to) = (escape(&title), escape(&desc), escape(&to));
    let to_js = serde_json::to_string(&format!("{app}#s={id}")).unwrap_or_default().replace('<', "\\u003c");
    let go = if s.is_some() { format!("<meta http-equiv=\"refresh\" content=\"0; url={to}\"><script>location.replace({to_js})</script>") } else { String::new() };
    format!(
        "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">\
<title>{title}</title><meta property=\"og:type\" content=\"website\"><meta property=\"og:title\" content=\"{title}\">\
<meta property=\"og:description\" content=\"{desc}\"><meta name=\"description\" content=\"{desc}\">{go}</head>\
<body style=\"font:16px system-ui,sans-serif;margin:2rem\"><p><strong>{title}</strong><br>{desc}</p><p><a href=\"{to}\">Open in the journey planner</a></p></body></html>"
    )
}

async fn page(State(shares): State<Arc<Shares>>, Path(id): Path<String>) -> Response {
    let (sh, key) = (shares.clone(), id.clone());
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
    use crate::moment::now_unix;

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
    fn roundtrip_validation_rate_limit_html_and_sweep() {
        let now = now_unix();
        let s = trip(now);
        assert!(valid(&s, now) && valid(&Shared { rides: String::new(), description: String::new(), ..s.clone() }, now));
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
        ] {
            assert!(!valid(&b, now), "{b:?}");
        }
        assert!(serde_json::from_str::<Shared>(r#"{"from":{"title":"A","lngLat":[1,2],"photo":"x"},"to":{"title":"B","lngLat":[1,2]},"mode":"dep","at":1,"rides":""}"#).is_err());

        let ids: std::collections::HashSet<String> = (0..1000).map(|_| new_id().unwrap()).collect();
        assert_eq!(ids.len(), 1000);
        assert!(ids.iter().all(|i| valid_id(i)));

        let dir = temp_dir("all");
        let shares = Shares::open(dir.clone(), DEFAULT_APP.into());
        let id = shares.save(&s).unwrap();
        assert!(valid_id(&id));
        assert_eq!(shares.load(&id), Some(s.clone()));
        assert_eq!(shares.known(&s), Some(id.clone()));
        assert_eq!(shares.known(&Shared { description: "other".into(), ..s.clone() }), None);
        assert_eq!(shares.load("0000000000"), None);
        assert_eq!(shares.load("../../etc/x"), None);
        let from_app: Shared = serde_json::from_str(
            r#"{"from":{"title":"A","lngLat":[7.4,46.9]},"to":{"title":"B","lngLat":[8.5,47.3],"kanteId":"st:1","subtitle":"x"},"mode":"arr","at":1796248780,"rides":"","description":""}"#,
        )
        .unwrap();
        assert_eq!(from_app.to.kante_id.as_deref(), Some("st:1"));

        assert_eq!(shares.sweep(std::time::Duration::from_secs(3_600)), 1);
        assert_eq!(shares.sweep(std::time::Duration::ZERO), 0);
        assert_eq!(shares.load(&id), None);

        let lim = Shares::new(PathBuf::new(), DEFAULT_APP.into());
        let t = 1_000_000;
        for _ in 0..PER_CLIENT_HOUR {
            assert!(lim.allow("1.2.3.4", t));
        }
        assert!(!lim.allow("1.2.3.4", t + 10));
        assert!(lim.allow("5.6.7.8", t + 10));
        assert!(lim.allow("1.2.3.4", t + 3_600));

        let html = page_html(DEFAULT_APP, "Ab3dE6fG9h", Some(&s));
        assert!(html.contains("<title>Bern, Bahnhof → Café &lt;A&amp;B&gt; &quot;1&quot;</title>"));
        assert!(html.contains("og:description\" content=\"12:00 – 13:00 · IC 8 → Tram 6\""));
        assert!(html.contains("url=https://justmycode37.github.io/Santiago-de-Claude/#s=Ab3dE6fG9h\""));
        assert!(html.contains("location.replace(\"https://justmycode37.github.io/Santiago-de-Claude/#s=Ab3dE6fG9h\")"));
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
        let shares = Shares::open(dir.clone(), "https://app.test/".into());
        let s = trip(now_unix());
        let (id, new) = keep(&shares, s.clone(), "1.2.3.4").await.unwrap();
        assert!(new && valid_id(&id));
        assert_eq!(fetch(&shares, id.clone()).await, Some(s.clone()));
        assert_eq!(fetch(&shares, "0000000000".into()).await, None);
        assert_eq!(fetch(&shares, "../../x".into()).await, None);

        let router = routes(shares.clone());
        let call = |path: &str| {
            let r = router.clone();
            let req = axum::http::Request::get(path).body(axum::body::Body::empty()).unwrap();
            async move {
                let (parts, body) = r.oneshot(req).await.unwrap().into_parts();
                (parts.status, parts.headers, String::from_utf8(body.collect().await.unwrap().to_bytes().to_vec()).unwrap())
            }
        };
        let (status, headers, body) = call(&format!("/s/{id}")).await;
        assert_eq!(status, StatusCode::OK);
        assert!(headers[header::CONTENT_TYPE].to_str().unwrap().starts_with("text/html"));
        assert!(body.contains(&format!("https://app.test/#s={id}")));
        let (status, _, body) = call("/s/nope").await;
        assert_eq!(status, StatusCode::NOT_FOUND);
        assert!(!body.contains("#s="));

        assert_eq!(keep(&shares, Shared { mode: "x".into(), ..s.clone() }, "1.2.3.4").await.unwrap_err().0, StatusCode::BAD_REQUEST);
        for _ in 0..PER_CLIENT_HOUR + 5 {
            assert_eq!(keep(&shares, s.clone(), "9.9.9.9").await.unwrap(), (id.clone(), false));
        }
        for i in 0..PER_CLIENT_HOUR {
            assert!(keep(&shares, Shared { description: format!("{i}"), ..s.clone() }, "9.9.9.9").await.unwrap().1);
        }
        assert_eq!(keep(&shares, Shared { description: "more".into(), ..s.clone() }, "9.9.9.9").await.unwrap_err().0, StatusCode::TOO_MANY_REQUESTS);
        let _ = std::fs::remove_dir_all(dir);
    }
}
