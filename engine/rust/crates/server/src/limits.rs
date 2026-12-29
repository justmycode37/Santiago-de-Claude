//! Per-client request rate limiting and bounded in-flight concurrency behind a reverse proxy.

use axum::{
    body::{Body, Bytes, HttpBody},
    extract::{Request, State},
    http::{header::CONTENT_LENGTH, HeaderMap, StatusCode},
    middleware::Next,
    response::{IntoResponse, Response},
};
use http_body::{Frame, SizeHint};
use parking_lot::Mutex;
use rustc_hash::FxHashMap;
use std::{
    net::IpAddr,
    pin::Pin,
    sync::Arc,
    task::{Context, Poll},
    time::{Duration, Instant},
};

const MOST: f64 = 900.0;
const A_SECOND: f64 = 20.0;
const AT_ONCE: usize = 24;
const ALL_AT_ONCE: usize = 256;
const ASKERS: usize = 10_000;
const ANSWER: Duration = Duration::from_secs(60);

struct Asker {
    left: f64,
    at: Instant,
    now: usize,
}
impl Asker {
    fn refill(&mut self, at: Instant) {
        let s = at.saturating_duration_since(self.at).as_secs_f64();
        self.left = (self.left + s * A_SECOND).min(MOST);
        self.at = self.at.max(at);
    }
    fn is_back(&self, at: Instant) -> bool {
        let s = at.saturating_duration_since(self.at).as_secs_f64();
        self.now == 0 && self.left + s * A_SECOND >= MOST
    }
}
#[derive(Default)]
struct Book {
    askers: FxHashMap<String, Asker>,
    now: usize,
}
#[derive(Clone, Default)]
pub struct Limits(Arc<Mutex<Book>>);

struct Turn(Limits, String);
impl Drop for Turn {
    fn drop(&mut self) {
        let mut b = self.0 .0.lock();
        b.now -= 1;
        if let Some(a) = b.askers.get_mut(&self.1) {
            a.now -= 1;
        }
    }
}

struct Held(Body, #[allow(dead_code)] Turn);
impl HttpBody for Held {
    type Data = Bytes;
    type Error = axum::Error;
    fn poll_frame(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<Option<Result<Frame<Bytes>, axum::Error>>> {
        Pin::new(&mut self.0).poll_frame(cx)
    }
    fn is_end_stream(&self) -> bool {
        self.0.is_end_stream()
    }
    fn size_hint(&self) -> SizeHint {
        self.0.size_hint()
    }
}

pub fn asker(headers: &HeaderMap) -> Option<String> {
    let all = headers.get_all("x-forwarded-for").iter().next_back()?;
    let last = all.to_str().unwrap_or("").rsplit(',').next().unwrap_or("").trim();
    Some(match last.parse::<IpAddr>().map(|ip| ip.to_canonical()) {
        Ok(IpAddr::V6(ip)) => ip.segments()[..4].iter().map(|s| format!("{s:x}:")).collect(),
        Ok(ip) => ip.to_string(),
        Err(_) => "?".into(),
    })
}

fn cost(path: &str) -> f64 {
    match path.rsplit('/').next().unwrap_or("") {
        "Plan" | "PlanWalk" => 5.0,
        _ => 1.0,
    }
}

impl Limits {
    fn turn(&self, who: String, path: &str, at: Instant) -> Option<Turn> {
        let (mut b, cost) = (self.0.lock(), cost(path));
        if b.askers.len() >= ASKERS && !b.askers.contains_key(&who) {
            b.askers.retain(|_, a| !a.is_back(at));
            if b.askers.len() >= ASKERS {
                b.askers.retain(|_, a| a.now != 0);
            }
        }
        let all = b.now;
        let a = b.askers.entry(who.clone()).or_insert(Asker { left: MOST, at, now: 0 });
        a.refill(at);
        if a.left < cost || a.now >= AT_ONCE || all >= ALL_AT_ONCE {
            return None;
        }
        a.left -= cost;
        a.now += 1;
        b.now += 1;
        Some(Turn(self.clone(), who))
    }
    fn sent(&self, who: &str, bytes: u64) {
        if let Some(a) = self.0.lock().askers.get_mut(who) {
            a.left -= bytes as f64 / 1e6;
        }
    }
    async fn answer(&self, who: String, req: Request, next: Next) -> Result<Response, bool> {
        let turn = self.turn(who.clone(), req.uri().path(), Instant::now()).ok_or(true)?;
        let res = tokio::time::timeout(ANSWER, next.run(req)).await.map_err(|_| false)?;
        let said = res.headers().get(CONTENT_LENGTH).and_then(|v| v.to_str().ok()?.parse().ok());
        self.sent(&who, said.or(res.body().size_hint().exact()).unwrap_or(0));
        Ok(res.map(|body| Body::new(Held(body, turn))))
    }
}

pub async fn questions(State(limits): State<Limits>, req: Request, next: Next) -> Response {
    let Some(who) = asker(req.headers()) else { return next.run(req).await };
    limits.answer(who, req, next).await.unwrap_or_else(|too_many| {
        if too_many {
            tonic::Status::resource_exhausted("too many questions; try again").into_http()
        } else {
            tonic::Status::deadline_exceeded("the question took too long").into_http()
        }
    })
}

pub async fn pages(State(limits): State<Limits>, req: Request, next: Next) -> Response {
    let Some(who) = asker(req.headers()) else { return next.run(req).await };
    limits.answer(who, req, next).await.unwrap_or_else(|too_many| {
        if too_many {
            (StatusCode::TOO_MANY_REQUESTS, [("retry-after", "10")]).into_response()
        } else {
            StatusCode::REQUEST_TIMEOUT.into_response()
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    const PLAN: &str = "/kante.v1.Engine/Plan";
    const SEARCH: &str = "/kante.v1.Engine/Search";

    fn from(lines: &[&str]) -> Option<String> {
        let mut h = HeaderMap::new();
        for l in lines {
            h.append("x-forwarded-for", l.parse().unwrap());
        }
        asker(&h)
    }

    #[test]
    fn asker_rate_and_concurrency_limits() {
        assert_eq!(from(&[]), None);
        assert_eq!(from(&["9.9.9.9, 1.2.3.4"]).as_deref(), Some("1.2.3.4"));
        assert_eq!(from(&["::ffff:1.2.3.4"]).as_deref(), Some("1.2.3.4"));
        assert_eq!(from(&["2001:db8:1:2:3::4"]), from(&["2001:db8:1:2:ffff::"]));
        assert_ne!(from(&["2001:db8:1:2::"]), from(&["2001:db8:1:3::"]));
        assert_eq!(from(&["nonsense"]).as_deref(), Some("?"));

        let (l, t0) = (Limits::default(), Instant::now());
        let ask = |who: &str, t: Instant| l.turn(who.into(), PLAN, t).is_some();
        assert!((0..180).all(|_| ask("a", t0)));
        assert!(!ask("a", t0) && ask("b", t0));
        assert!(ask("a", t0 + Duration::from_millis(250)) && !ask("a", t0 + Duration::from_millis(250)));

        let mut held: Vec<_> = (0..AT_ONCE).map(|_| l.turn("c".into(), SEARCH, t0).unwrap()).collect();
        assert!(l.turn("c".into(), SEARCH, t0).is_none());
        held.clear();
        assert!(l.turn("c".into(), SEARCH, t0).is_some() && l.0.lock().now == 0);
    }

    #[tokio::test]
    async fn too_many_returns_grpc_resource_exhausted_and_429() {
        use axum::{body::Body, middleware::from_fn_with_state, routing::any, Router};
        use tower::ServiceExt;
        let limits = Limits::default();
        let app = Router::new()
            .route(PLAN, any(|| async { "" }))
            .layer(from_fn_with_state(limits.clone(), questions))
            .layer(tonic_web::GrpcWebLayer::new())
            .merge(Router::new().route("/page/x", any(|| async { "" })).layer(from_fn_with_state(limits, pages)));
        let ask = |path: &str, who: Option<&str>| {
            let mut req = Request::post(path).header("content-type", "application/grpc-web+proto");
            if let Some(who) = who {
                req = req.header("x-forwarded-for", who);
            }
            app.clone().oneshot(req.body(Body::empty()).unwrap())
        };
        for _ in 0..180 {
            let res = ask(PLAN, Some("1.2.3.4")).await.unwrap();
            assert!(res.headers().get("grpc-status").is_none());
        }
        let mut last = (StatusCode::OK, None);
        for _ in 0..50 {
            let res = ask(PLAN, Some("1.2.3.4")).await.unwrap();
            last = (res.status(), res.headers().get("grpc-status").map(|s| s.to_str().unwrap().to_string()));
        }
        assert_eq!(last, (StatusCode::OK, Some("8".into())));
        assert_eq!(ask("/page/x", Some("1.2.3.5")).await.unwrap().status(), StatusCode::OK);
        for _ in 0..200 {
            let res = ask(PLAN, None).await.unwrap();
            assert!(res.headers().get("grpc-status").is_none());
        }
    }
}
