//! How much one asker may ask, as the server stands open to everybody. Who asks is said by the proxy in front of it; a
//! question without that comes from this machine itself and is not counted.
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

/// What an asker has saved up at most, and gets back every second. A question costs 1, one that has to search for ways 5, a file 0.1
/// and 1 more for every MB.
const MOST: f64 = 900.0;
const A_SECOND: f64 = 20.0;
/// The same for what is asked of somebody else in turn (the formations): there are 18 000 a day for everybody.
const MOST_OUT: f64 = 30.0;
const A_SECOND_OUT: f64 = 1.0 / 6.0;
/// Being answered at once, until the last byte is with them: questions, files, open streams. Of one asker (an app fetches 24 files at
/// a time, and several people may be behind one address) and of all.
const AT_ONCE: [usize; 3] = [24, 64, 16];
const ALL_AT_ONCE: [usize; 3] = [256, 512, 200];
/// So many askers are remembered; then those who have everything back are forgotten, and if that is not enough, all who wait for nothing.
const ASKERS: usize = 10_000;
/// Until an answer begins, its question having come in: a question that comes in drop by drop is not waited for.
const ANSWER: Duration = Duration::from_secs(60);

#[derive(Clone, Copy)]
enum Kind {
    Question,
    File,
    Stream,
}
struct Asker {
    left: f64,
    out: f64,
    at: Instant,
    now: [usize; 3],
}
impl Asker {
    fn refill(&mut self, at: Instant) {
        let s = at.saturating_duration_since(self.at).as_secs_f64();
        self.left = (self.left + s * A_SECOND).min(MOST);
        self.out = (self.out + s * A_SECOND_OUT).min(MOST_OUT);
        self.at = self.at.max(at);
    }
    fn is_back(&self, at: Instant) -> bool {
        let s = at.saturating_duration_since(self.at).as_secs_f64();
        self.now == [0; 3] && self.left + s * A_SECOND >= MOST && self.out + s * A_SECOND_OUT >= MOST_OUT
    }
}
#[derive(Default)]
struct Book {
    askers: FxHashMap<String, Asker>,
    now: [usize; 3],
}
#[derive(Clone, Default)]
pub struct Limits(Arc<Mutex<Book>>);

/// Stands for a question until its answer is through.
struct Turn(Limits, String, Kind);
impl Drop for Turn {
    fn drop(&mut self) {
        let (mut b, kind) = (self.0 .0.lock(), self.2 as usize);
        b.now[kind] -= 1;
        if let Some(a) = b.askers.get_mut(&self.1) {
            a.now[kind] -= 1;
        }
    }
}
/// An answer on its way.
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

/// Who asks, for what the answer has to ask of somebody else.
#[derive(Clone)]
pub struct Asked(Limits, String);
impl Asked {
    pub fn may_ask_on(&self) -> bool {
        self.0.out(&self.1, Instant::now())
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
        _ if is_file(path) => 0.1,
        _ => 1.0,
    }
}

fn kind(path: &str) -> Kind {
    match path.rsplit('/').next().unwrap_or("") {
        "StreamVehicles" => Kind::Stream,
        _ if is_file(path) => Kind::File,
        _ => Kind::Question,
    }
}
fn is_file(path: &str) -> bool {
    path.starts_with("/client/") || path.starts_with("/live/")
}

impl Limits {
    fn turn(&self, who: String, path: &str, at: Instant) -> Option<Turn> {
        let (mut b, kind, cost) = (self.0.lock(), kind(path), cost(path));
        if b.askers.len() >= ASKERS && !b.askers.contains_key(&who) {
            b.askers.retain(|_, a| !a.is_back(at));
            if b.askers.len() >= ASKERS {
                b.askers.retain(|_, a| a.now != [0; 3]);
            }
        }
        let all = b.now[kind as usize];
        let a = b.askers.entry(who.clone()).or_insert(Asker { left: MOST, out: MOST_OUT, at, now: [0; 3] });
        a.refill(at);
        if a.left < cost || a.now[kind as usize] >= AT_ONCE[kind as usize] || all >= ALL_AT_ONCE[kind as usize] {
            return None;
        }
        a.left -= cost;
        a.now[kind as usize] += 1;
        b.now[kind as usize] += 1;
        Some(Turn(self.clone(), who, kind))
    }
    /// What a long answer costs is known once it is there: it goes out, and those after it wait.
    fn sent(&self, who: &str, bytes: u64) {
        if let Some(a) = self.0.lock().askers.get_mut(who) {
            a.left -= bytes as f64 / 1e6;
        }
    }
    fn out(&self, who: &str, at: Instant) -> bool {
        let mut b = self.0.lock();
        let Some(a) = b.askers.get_mut(who) else { return false };
        a.refill(at);
        let is_left = a.out >= 1.0;
        a.out -= f64::from(u8::from(is_left));
        is_left
    }
    /// The answer, if there is room for the question and it comes in in time.
    async fn answer(&self, who: String, mut req: Request, next: Next) -> Result<Response, bool> {
        let turn = self.turn(who.clone(), req.uri().path(), Instant::now()).ok_or(true)?;
        req.extensions_mut().insert(Asked(self.clone(), who.clone()));
        let res = tokio::time::timeout(ANSWER, next.run(req)).await.map_err(|_| false)?;
        let said = res.headers().get(CONTENT_LENGTH).and_then(|v| v.to_str().ok()?.parse().ok());
        self.sent(&who, said.or(res.body().size_hint().exact()).unwrap_or(0));
        Ok(res.map(|body| Body::new(Held(body, turn))))
    }
}

/// Before the API's questions: too many are told so in the API's own words.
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
/// The same before pages and files.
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
    const STREAM: &str = "/kante.v1.Engine/StreamVehicles";
    const FILE: &str = "/client/x/ground/1.bin";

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
        let ask = |who: &str, t: Instant| l.turn(who.into(), PLAN, t).is_some();
        assert!((0..180).all(|_| ask("a", t0)));
        assert!(!ask("a", t0) && ask("b", t0));
        assert!(ask("a", t0 + Duration::from_millis(250)) && !ask("a", t0 + Duration::from_millis(250)));
        assert!((0..8900).all(|_| l.turn("c".into(), FILE, t0).is_some()));
        // A long answer is paid for afterwards: what comes next waits.
        l.sent("b", 1_100_000_000);
        assert!(!ask("b", t0 + Duration::from_secs(10)) && ask("b", t0 + Duration::from_secs(11)));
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
            .merge(Router::new().route("/page/x", any(|| async { "" })).layer(from_fn_with_state(limits, pages)));
        let ask = |path: &str, who: Option<&str>| {
            let mut req = Request::post(path).header("content-type", "application/grpc-web+proto");
            if let Some(who) = who {
                req = req.header("x-forwarded-for", who);
            }
            app.clone().oneshot(req.body(Body::empty()).unwrap())
        };
        for _ in 0..180 {
            let res = ask("/kante.v1.Engine/Plan", Some("1.2.3.4")).await.unwrap();
            assert!(res.headers().get("grpc-status").is_none());
        }
        // (a little comes back while the test runs)
        let mut last = (StatusCode::OK, None);
        for _ in 0..50 {
            let res = ask("/kante.v1.Engine/Plan", Some("1.2.3.4")).await.unwrap();
            last = (res.status(), res.headers().get("grpc-status").map(|s| s.to_str().unwrap().to_string()));
        }
        assert_eq!(last, (StatusCode::OK, Some("8".into())));
        let mut page = StatusCode::OK;
        for _ in 0..50 {
            page = ask("/page/x", Some("1.2.3.4")).await.unwrap().status();
        }
        assert_eq!(page, StatusCode::TOO_MANY_REQUESTS);
        assert_eq!(ask("/page/x", Some("1.2.3.5")).await.unwrap().status(), StatusCode::OK);
        for _ in 0..200 {
            let res = ask("/kante.v1.Engine/Plan", None).await.unwrap();
            assert!(res.headers().get("grpc-status").is_none());
        }
    }

    #[test]
    fn only_so_many_at_once() {
        let (l, t0) = (Limits::default(), Instant::now());
        let ask = |who: String| l.turn(who, SEARCH, t0);
        let mut held: Vec<_> = (0..AT_ONCE[0]).map(|_| ask("a".into()).unwrap()).collect();
        assert!(ask("a".into()).is_none());
        // Files and streams have room of their own.
        assert!(l.turn("a".into(), FILE, t0).is_some() && l.turn("a".into(), STREAM, t0).is_some());
        held.pop();
        held.push(ask("a".into()).unwrap());
        held.extend((AT_ONCE[0]..ALL_AT_ONCE[0]).map(|i| ask(i.to_string()).unwrap()));
        assert!(ask("z".into()).is_none());
        held.clear();
        assert!(ask("z".into()).is_some() && l.0.lock().now == [0; 3]);
    }

    #[test]
    fn askers_are_forgotten_once_they_have_everything_back() {
        let (l, t0) = (Limits::default(), Instant::now());
        (0..ASKERS).for_each(|i| drop(l.turn(i.to_string(), PLAN, t0)));
        assert!(l.turn("new".into(), SEARCH, t0 + Duration::from_secs(1)).is_some());
        assert_eq!(l.0.lock().askers.len(), 1);
        // So many addresses at once shut nobody out: those who wait for nothing are forgotten all the same.
        let held = l.turn("held".into(), PLAN, t0);
        (0..ASKERS).for_each(|i| drop(l.turn(i.to_string(), PLAN, t0)));
        assert!(l.turn("newer".into(), SEARCH, t0).is_some() && l.0.lock().askers.contains_key("held"));
        drop(held);
    }

    #[test]
    fn nobody_uses_up_what_others_answer_for_us() {
        let (l, t0) = (Limits::default(), Instant::now());
        drop((l.turn("a".into(), SEARCH, t0), l.turn("b".into(), SEARCH, t0)));
        assert_eq!((0..50).filter(|_| l.out("a", t0)).count(), 30);
        assert!(l.out("b", t0) && !l.out("a", t0 + Duration::from_secs(5)) && l.out("a", t0 + Duration::from_secs(7)));
        // In a whole day not all there are.
        assert!(MOST_OUT + 86_400.0 * A_SECOND_OUT < 18_000.0);
    }

    #[tokio::test]
    async fn an_answer_counts_until_it_is_through() {
        use axum::{middleware::from_fn_with_state, routing::any, Router};
        use tower::ServiceExt;
        let limits = Limits::default();
        let app = Router::new()
            .route(
                STREAM,
                any(|| async { Body::from_stream(futures_util::stream::pending::<Result<Bytes, axum::Error>>()) }),
            )
            .route(SEARCH, any(|body: Bytes| async { body }))
            .layer(from_fn_with_state(limits.clone(), questions));
        let ask = |path: &str, body: Body| {
            app.clone().oneshot(Request::post(path).header("x-forwarded-for", "1.2.3.4").body(body).unwrap())
        };
        let mut open = vec![];
        for _ in 0..AT_ONCE[2] {
            open.push(ask(STREAM, Body::empty()).await.unwrap());
        }
        let status = |r: &Response| r.headers().get("grpc-status").map(|s| s.to_str().unwrap().to_string());
        assert!(open.iter().all(|r| status(r).is_none()));
        assert_eq!(status(&ask(STREAM, Body::empty()).await.unwrap()).as_deref(), Some("8"));
        assert!(status(&ask(SEARCH, Body::empty()).await.unwrap()).is_none());
        open.pop();
        assert!(status(&ask(STREAM, Body::empty()).await.unwrap()).is_none());
        // One that never comes in whole is not waited for.
        tokio::time::pause();
        let never = Body::from_stream(futures_util::stream::pending::<Result<Bytes, axum::Error>>());
        assert_eq!(status(&ask(SEARCH, never).await.unwrap()).as_deref(), Some("4"));
        drop(open);
        assert_eq!(limits.0.lock().now, [0; 3]);
    }
}
