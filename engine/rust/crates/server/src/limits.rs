//! How much one asker may ask, as the server stands open to everybody. Who asks is said by the proxy in front of it; a
//! question without that comes from this machine itself and is not counted.
use axum::{
    extract::{Request, State},
    http::{HeaderMap, StatusCode},
    middleware::Next,
    response::{IntoResponse, Response},
};
use parking_lot::Mutex;
use rustc_hash::FxHashMap;
use std::{net::IpAddr, sync::Arc, time::Instant};

/// What an asker has saved up at most, and gets back every second. A question costs 1, one that has to search for ways 5, a file 0.1.
const MOST: f64 = 300.0;
const A_SECOND: f64 = 10.0;
/// Questions being answered at once, of one asker and of all.
const AT_ONCE: usize = 24;
const ALL_AT_ONCE: usize = 256;
/// So many askers are remembered; then those who have everything back are forgotten.
const ASKERS: usize = 10_000;

struct Asker {
    left: f64,
    at: Instant,
    now: usize,
}
#[derive(Default)]
struct Book {
    askers: FxHashMap<String, Asker>,
    now: usize,
}
#[derive(Clone, Default)]
pub struct Limits(Arc<Mutex<Book>>);

/// Stands for a question while it is answered.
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

/// The address that the proxy in front saw: the last one, as the asker can write anything before it. Whoever has one
/// address of the new kind has 2^64 of them.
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
        "Plan" | "PlanWalk" | "Reach" => 5.0,
        _ if path.starts_with("/client/") || path.starts_with("/live/") => 0.1,
        _ => 1.0,
    }
}

impl Limits {
    fn turn(&self, who: String, cost: f64, at: Instant) -> Option<Turn> {
        let mut b = self.0.lock();
        if b.askers.len() >= ASKERS && !b.askers.contains_key(&who) {
            let back = |a: &Asker| a.left + at.saturating_duration_since(a.at).as_secs_f64() * A_SECOND >= MOST;
            b.askers.retain(|_, a| a.now > 0 || !back(a));
            if b.askers.len() >= ASKERS {
                return None;
            }
        }
        let all = b.now;
        let a = b.askers.entry(who.clone()).or_insert(Asker { left: MOST, at, now: 0 });
        a.left = (a.left + at.saturating_duration_since(a.at).as_secs_f64() * A_SECOND).min(MOST);
        a.at = at;
        if a.left < cost || a.now >= AT_ONCE || all >= ALL_AT_ONCE {
            return None;
        }
        a.left -= cost;
        a.now += 1;
        b.now += 1;
        Some(Turn(self.clone(), who))
    }
}

/// Before the API's questions: too many are told so in the API's own words.
pub async fn questions(State(limits): State<Limits>, req: Request, next: Next) -> Response {
    let Some(who) = asker(req.headers()) else { return next.run(req).await };
    match limits.turn(who, cost(req.uri().path()), Instant::now()) {
        Some(_turn) => next.run(req).await,
        None => tonic::Status::resource_exhausted("too many questions; try again").into_http(),
    }
}
/// The same before pages and files.
pub async fn pages(State(limits): State<Limits>, req: Request, next: Next) -> Response {
    let Some(who) = asker(req.headers()) else { return next.run(req).await };
    match limits.turn(who, cost(req.uri().path()), Instant::now()) {
        Some(_turn) => next.run(req).await,
        None => (StatusCode::TOO_MANY_REQUESTS, [("retry-after", "10")]).into_response(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;

    fn from(lines: &[&str]) -> Option<String> {
        let mut h = HeaderMap::new();
        for l in lines {
            h.append("x-forwarded-for", l.parse().unwrap());
        }
        asker(&h)
    }

    #[test]
    fn the_asker_is_whom_the_proxy_saw() {
        assert_eq!(from(&[]), None);
        assert_eq!(from(&["9.9.9.9, 1.2.3.4"]).as_deref(), Some("1.2.3.4"));
        assert_eq!(from(&["9.9.9.9", "1.2.3.4"]).as_deref(), Some("1.2.3.4"));
        assert_eq!(from(&["::ffff:1.2.3.4"]).as_deref(), Some("1.2.3.4"));
        assert_eq!(from(&["2001:db8:1:2:3::4"]), from(&["2001:db8:1:2:ffff::"]));
        assert_ne!(from(&["2001:db8:1:2::"]), from(&["2001:db8:1:3::"]));
        assert_eq!(from(&["nonsense"]).as_deref(), Some("?"));
    }

    #[test]
    fn what_is_spent_comes_back_and_nobody_else_pays_for_it() {
        let (l, t0) = (Limits::default(), Instant::now());
        let ask = |who: &str, t: Instant| l.turn(who.into(), cost("/kante.v1.Engine/Plan"), t).is_some();
        assert!((0..60).all(|_| ask("a", t0)));
        assert!(!ask("a", t0) && ask("b", t0));
        assert!(ask("a", t0 + Duration::from_millis(500)) && !ask("a", t0 + Duration::from_millis(500)));
        assert!((0..2900).all(|_| l.turn("c".into(), cost("/client/x/ground/1"), t0).is_some()));
    }

    #[tokio::test]
    async fn too_many_are_told_so_and_this_machine_never_is() {
        use axum::{body::Body, middleware::from_fn_with_state, routing::any, Router};
        use tower::ServiceExt;
        let limits = Limits::default();
        let app = Router::new()
            .route("/kante.v1.Engine/Plan", any(|| async { "" }))
            .layer(from_fn_with_state(limits.clone(), questions))
            .layer(tonic_web::GrpcWebLayer::new())
            .merge(Router::new().route("/s/x", any(|| async { "" })).layer(from_fn_with_state(limits, pages)));
        let ask = |path: &str, who: Option<&str>| {
            let mut req = Request::post(path).header("content-type", "application/grpc-web+proto");
            if let Some(who) = who {
                req = req.header("x-forwarded-for", who);
            }
            app.clone().oneshot(req.body(Body::empty()).unwrap())
        };
        for _ in 0..60 {
            let res = ask("/kante.v1.Engine/Plan", Some("1.2.3.4")).await.unwrap();
            assert!(res.headers().get("grpc-status").is_none());
        }
        let res = ask("/kante.v1.Engine/Plan", Some("1.2.3.4")).await.unwrap();
        assert_eq!((res.status(), &res.headers()["grpc-status"]), (StatusCode::OK, &"8".parse().unwrap()));
        assert_eq!(ask("/s/x", Some("1.2.3.4")).await.unwrap().status(), StatusCode::TOO_MANY_REQUESTS);
        assert_eq!(ask("/s/x", Some("1.2.3.5")).await.unwrap().status(), StatusCode::OK);
        for _ in 0..100 {
            let res = ask("/kante.v1.Engine/Plan", None).await.unwrap();
            assert!(res.headers().get("grpc-status").is_none());
        }
    }

    #[test]
    fn only_so_many_at_once() {
        let (l, t0) = (Limits::default(), Instant::now());
        let ask = |who: String| l.turn(who, 1.0, t0);
        let mut held: Vec<_> = (0..AT_ONCE).map(|_| ask("a".into()).unwrap()).collect();
        assert!(ask("a".into()).is_none());
        held.pop();
        held.push(ask("a".into()).unwrap());
        held.extend((AT_ONCE..ALL_AT_ONCE).map(|i| ask(i.to_string()).unwrap()));
        assert!(ask("z".into()).is_none());
        held.clear();
        assert!(ask("z".into()).is_some() && l.0.lock().now == 0);
    }

    #[test]
    fn askers_are_forgotten_once_they_have_everything_back() {
        let (l, t0) = (Limits::default(), Instant::now());
        (0..ASKERS).for_each(|i| drop(l.turn(i.to_string(), 5.0, t0)));
        assert!(l.turn("new".into(), 1.0, t0).is_none());
        assert!(l.turn("new".into(), 1.0, t0 + Duration::from_secs(1)).is_some());
        assert_eq!(l.0.lock().askers.len(), 1);
    }
}
